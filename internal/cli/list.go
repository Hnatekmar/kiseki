package cli

import (
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"sort"
	"strings"
	"sync"

	"forgejo.srv.hnatekmar.dev/hnatekmar/kiseki/internal/kube"
	"forgejo.srv.hnatekmar.dev/hnatekmar/kiseki/internal/state"
)

// phase is the cluster question each row asks. It is a variable so tests can
// answer it without a cluster; production always uses kube.Phase.
var phase = kube.Phase

// sshAddress resolves a discovered environment's LoadBalancer address, and
// discover finds environments the cluster knows that local state does not.
// Variables for the same reason as phase: `list` must be testable with neither
// cluster nor state.
var (
	sshAddress = kube.SSHAddress
	discover   = kube.Discover
)

// envJSON is the --json shape of one row. The field order matches the Bash
// emitter byte for byte, and it is the only place the shape is written down.
type envJSON struct {
	Name      string `json:"name"`
	Context   string `json:"context"`
	Port      int    `json:"port"`
	Address   string `json:"address"`
	Namespace string `json:"namespace"`
	Phase     string `json:"phase"`
	URL       string `json:"url"`
}

type listOptions struct {
	json bool
}

func (o *listOptions) register(fs *flag.FlagSet) {
	fs.BoolVar(&o.json, "json", false, "print one JSON array on stdout")
}

func runList(args []string, out, errw io.Writer) int {
	var opts listOptions
	fs := newFlagSet("list", "[--json]", errw)
	opts.register(fs)
	if code, ok := parseFlags(fs, args, errw); !ok {
		return code
	}

	envs, err := state.LoadAll()
	if err != nil {
		fmt.Fprintf(errw, "kiseki: %v\n", err)
		return 1
	}

	// Environments the cluster knows that state does not: created from another
	// machine, or with a state directory that is gone. A namespace named
	// kiseki-<name> in any context of the kubeconfig is the record; a row is
	// identified by (name, context), so a same-named env in another context
	// still gets its own row.
	known := make(map[string]bool, len(envs))
	for _, env := range envs {
		known[env.Name+"\x00"+env.Context] = true
	}
	for _, ref := range discover("") {
		key := ref.Name + "\x00" + ref.Context
		if known[key] {
			continue
		}
		known[key] = true
		envs = append(envs, state.Env{Name: ref.Name, Context: ref.Context})
	}

	if len(envs) == 0 {
		if opts.json {
			fmt.Fprintln(out, "[]")
		} else {
			fmt.Fprintln(out, "No environments found.")
		}
		return 0
	}

	sort.Slice(envs, func(i, j int) bool {
		if envs[i].Name != envs[j].Name {
			return envs[i].Name < envs[j].Name
		}
		return envs[i].Context < envs[j].Context
	})

	// One row per environment. Rows are filled concurrently because each one asks
	// a cluster with its own deadline: ten environments behind a dead VPN should
	// cost one deadline, not ten. Writing to a fixed index keeps the output in
	// name order.
	rows := make([]envJSON, len(envs))
	failures := make([]error, len(envs))

	var wg sync.WaitGroup
	for i, env := range envs {
		wg.Add(1)
		go func(i int, env state.Env) {
			defer wg.Done()
			word, err := phase(env.Context, env.Namespace(), env.Kubeconfig)
			// The Service is the live record of the endpoint: it covers both a
			// discovered env (no state) and a state env whose address changed or
			// that gained a LoadBalancer Service through a chart upgrade. The
			// recorded address is the fallback when the lookup fails.
			addr := env.Address
			if a, aerr := sshAddress(env.Context, env.Namespace(), env.Kubeconfig); aerr != nil {
				if err == nil {
					err = aerr
				}
			} else if a != "" {
				addr = a
			}
			rows[i] = envJSON{
				Name:      env.Name,
				Context:   env.Context,
				Port:      env.Port,
				Address:   addr,
				Namespace: env.Namespace(),
				Phase:     word,
				URL:       env.URL,
			}
			failures[i] = err
		}(i, env)
	}
	wg.Wait()

	// The table and the JSON document are the only things on stdout; the reason a
	// row says "unreachable" goes to stderr, where it cannot corrupt either.
	for i, err := range failures {
		if err == nil {
			continue
		}
		// Name the environment once: clientcmd already includes the context in
		// its own message, and repeating it reads like two errors.
		if strings.Contains(err.Error(), envs[i].Context) {
			fmt.Fprintf(errw, "kiseki: %v\n", err)
		} else {
			fmt.Fprintf(errw, "kiseki: %s: %v\n", envs[i].Context, err)
		}
	}

	if opts.json {
		return printJSON(out, errw, rows)
	}

	fmt.Fprintf(out, "%-20s %-25s %-8s %-16s %-20s %-12s %s\n", "NAME", "CONTEXT", "PORT", "ADDRESS", "NAMESPACE", "PHASE", "URL")
	fmt.Fprintln(out, strings.Repeat("-", 120))
	for _, row := range rows {
		fmt.Fprintf(out, "%-20s %-25s %-8d %-16s %-20s %-12s %s\n", row.Name, row.Context, row.Port, row.Address, row.Namespace, row.Phase, row.URL)
	}
	return 0
}

func printJSON(out, errw io.Writer, rows []envJSON) int {
	enc := json.NewEncoder(out)
	// A URL with & in it must not come out as \u0026: the Bash emitter did not
	// escape it, and neither should this one.
	enc.SetEscapeHTML(false)
	if err := enc.Encode(rows); err != nil {
		fmt.Fprintf(errw, "kiseki: %v\n", err)
		return 1
	}
	return 0
}
