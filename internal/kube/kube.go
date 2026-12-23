// Package kube reads cluster state through client-go.
//
// Reads go through the typed client rather than `kubectl -o json`. Three reasons,
// in order of weight: the client takes a context, so an API server that accepts
// a connection and never answers cannot hang `kiseki list`; it removes kubectl
// and its JSON formatting from the read path, so a parse failure is no longer
// indistinguishable from a dead cluster; and pinning the kubeconfig file becomes
// a field on the loading rules instead of an environment variable spliced into a
// child process.
//
// Helm stays a child process. It is a release tool, not an API client, and the
// Bash `create`/`destroy` paths still drive both helm and kubectl.
package kube

import (
	"context"
	"path/filepath"
	"regexp"
	"sort"
	"sync"
	"time"

	apierrors "k8s.io/apimachinery/pkg/api/errors"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/client-go/kubernetes"
	"k8s.io/client-go/tools/clientcmd"
)

// Timeout bounds one cluster question. It is deliberately short: `list` asks
// once per environment, and a context behind a dead VPN should read as
// unreachable in seconds rather than holding up the rows after it.
const Timeout = 5 * time.Second

// Pod is the part of a pod the CLI reports on.
type Pod struct {
	Name  string
	Phase string
}

// GetPods lists the pods matching selector in ns.
func GetPods(ctx context.Context, contextName, ns, selector, kubeconfig string) ([]Pod, error) {
	cs, err := client(contextName, kubeconfig)
	if err != nil {
		return nil, err
	}
	return listPods(ctx, cs, ns, selector)
}

// Phase is the word `kiseki list` prints for one environment, plus the reason
// when the word is "unreachable". Returning the error matters: an RBAC Forbidden
// on a healthy cluster and an expired credential both read as "unreachable", and
// without the cause the operator chases the wrong problem.
func Phase(contextName, ns, kubeconfig string) (string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), Timeout)
	defer cancel()

	pods, err := GetPods(ctx, contextName, ns, "app.kubernetes.io/instance="+ns, kubeconfig)
	return phaseWord(pods, err), err
}

// SSHAddress is the external address (IP, else hostname) of the environment's
// ssh LoadBalancer Service, the `<ns>-ssh` Service the chart renders. It is
// empty when the cluster gives the Service no address — it stays <pending> on
// a cluster with no load balancer (kind) — and when the chart predates the
// Service; a missing Service is not an error.
func SSHAddress(contextName, ns, kubeconfig string) (string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), Timeout)
	defer cancel()

	cs, err := client(contextName, kubeconfig)
	if err != nil {
		return "", err
	}
	svc, err := cs.CoreV1().Services(ns).Get(ctx, ns+"-ssh", metav1.GetOptions{})
	if apierrors.IsNotFound(err) {
		return "", nil
	}
	if err != nil {
		return "", err
	}
	if len(svc.Status.LoadBalancer.Ingress) == 0 {
		return "", nil
	}
	if ip := svc.Status.LoadBalancer.Ingress[0].IP; ip != "" {
		return ip, nil
	}
	return svc.Status.LoadBalancer.Ingress[0].Hostname, nil
}

// discoverName is the naming rule create enforces (internal/state's envName)
// applied to a namespace: `kiseki-` plus a valid environment name, so a
// stray namespace like `kiseki-` or `kiseki-Foo` is not reported as one.
var discoverName = regexp.MustCompile(`^kiseki-([a-z0-9](?:[a-z0-9-]{0,28}[a-z0-9])?)$`)

// EnvRef names an environment found in the cluster rather than in local state.
type EnvRef struct {
	Name    string
	Context string
}

// Discover lists environments across every context of the kubeconfig: a
// namespace named kiseki-<name> is the record. This is how a machine with only
// the CLI and a kubeconfig sees environments it never created. Contexts are
// asked concurrently so a dead one costs one timeout, not one per row; a
// context that cannot be read contributes nothing.
func Discover(kubeconfig string) []EnvRef {
	rules := loadingRules(kubeconfig)
	raw, err := clientcmd.NewNonInteractiveDeferredLoadingClientConfig(rules, &clientcmd.ConfigOverrides{}).RawConfig()
	if err != nil {
		return nil
	}

	var (
		mu  sync.Mutex
		wg  sync.WaitGroup
		out []EnvRef
	)
	for ctxName := range raw.Contexts {
		wg.Add(1)
		go func(ctxName string) {
			defer wg.Done()
			cs, err := client(ctxName, kubeconfig)
			if err != nil {
				return
			}
			ctx, cancel := context.WithTimeout(context.Background(), Timeout)
			defer cancel()
			list, err := cs.CoreV1().Namespaces().List(ctx, metav1.ListOptions{})
			if err != nil {
				return
			}
			var refs []EnvRef
			for _, n := range list.Items {
				if m := discoverName.FindStringSubmatch(n.Name); m != nil {
					refs = append(refs, EnvRef{Name: m[1], Context: ctxName})
				}
			}
			mu.Lock()
			out = append(out, refs...)
			mu.Unlock()
		}(ctxName)
	}
	wg.Wait()
	sort.Slice(out, func(i, j int) bool {
		if out[i].Name != out[j].Name {
			return out[i].Name < out[j].Name
		}
		return out[i].Context < out[j].Context
	})
	return out
}

// listPods takes a client, not a kubeconfig, so tests can pass client-go's fake
// and run without a cluster.
func listPods(ctx context.Context, cs kubernetes.Interface, ns, selector string) ([]Pod, error) {
	list, err := cs.CoreV1().Pods(ns).List(ctx, metav1.ListOptions{LabelSelector: selector})
	if err != nil {
		return nil, err
	}

	pods := make([]Pod, 0, len(list.Items))
	for _, item := range list.Items {
		pods = append(pods, Pod{Name: item.Name, Phase: string(item.Status.Phase)})
	}
	return pods, nil
}

// phaseWord is the status column: the first pod's phase, "no pods" when the
// namespace holds none, or "unreachable" for any failure.
func phaseWord(pods []Pod, err error) string {
	switch {
	case err != nil:
		return "unreachable"
	case len(pods) == 0:
		return "no pods"
	default:
		return pods[0].Phase
	}
}

// loadingRules pins the client to the kubeconfig the environment was created
// with. `create.sh` records $KUBECONFIG verbatim, and KUBECONFIG is a list
// separated by os.PathListSeparator: ExplicitPath would take the whole list as
// one filename, so a machine with several kubeconfigs would read as
// "unreachable" for an environment the shell version lists fine.
func loadingRules(kubeconfig string) *clientcmd.ClientConfigLoadingRules {
	rules := clientcmd.NewDefaultClientConfigLoadingRules()
	if kubeconfig == "" {
		return rules
	}
	if paths := filepath.SplitList(kubeconfig); len(paths) == 1 {
		rules.ExplicitPath = paths[0]
	} else {
		rules.Precedence = paths
	}
	return rules
}

// client is pinned to the kubeconfig the environment was created with: a context
// name alone is ambiguous, because it can live in any file named by KUBECONFIG.
func client(contextName, kubeconfig string) (kubernetes.Interface, error) {
	rules := loadingRules(kubeconfig)

	// Errors are returned unwrapped: clientcmd already names the context, and the
	// caller adds it when printing ("kiseki: <context>: ...") without repeating it.
	cfg, err := clientcmd.NewNonInteractiveDeferredLoadingClientConfig(
		rules,
		&clientcmd.ConfigOverrides{CurrentContext: contextName},
	).ClientConfig()
	if err != nil {
		return nil, err
	}

	return kubernetes.NewForConfig(cfg)
}
