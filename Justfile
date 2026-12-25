set shell := ["bash", "-cu"]

# Syntax first: a broken script fails here in a second, not after a cluster boots.
# bash -n takes ONE script: extra words become that script's positional arguments,
# so `bash -n a.sh b.sh` never looks at b.sh. Hence the loop.
syntax:
    @for f in scripts/*.sh scripts/ci/*.sh scripts/kiseki.d/*.sh charts/kiseki/static/up.sh; do \
        bash -n "$f" || exit 1; \
    done
    @echo "bash -n: ok"

# The Go CLI, built next to the source it replaces. build/ is gitignored; the
# installed `kiseki` is still the Bash one until the port reaches install.sh.
build:
    @mkdir -p build
    go build -o build/kiseki ./cmd/kiseki

# Build and push the kiseki base image. Bakes the provisioning prerequisites
# (sshd, zsh, git, curl, tar, findutils, python3, gcc, make, socat, nodejs, nodejs-npm,
# docker-cli, procps-ng, hostname, iproute, which, lsof, diffutils, patch)
# into the image so a pod start does not fetch them from Fedora mirrors.
# Packages under hnatekmar/kiseki are anonymously pullable; no pull secret.
fedora := "45"
# Immutable tag: bump the revision here (and in charts/kiseki/values.yaml) on
# every rebuild. pullPolicy is IfNotPresent, so a reused tag leaves nodes running
# whatever layers they cached first.
image_rev := "8"
# just does not interpolate inside assignments: concatenate explicitly.
image_tag := "fedora" + fedora + "-" + image_rev
registry := "forgejo.srv.hnatekmar.dev/hnatekmar/kiseki/base"
base-image:
    docker build --platform linux/amd64 \
        --build-arg FEDORA_VERSION={{fedora}} \
        -t {{registry}}:{{image_tag}} images/base

base-image-push base-image:
    docker push {{registry}}:{{image_tag}}

# Build the release artifacts without publishing. Needs goreleaser; the tarball
# carries the chart, so an unpacked archive can render its own example.
release-snapshot:
    TMPDIR=${TMPDIR:-/tmp} goreleaser release --snapshot --clean --skip=publish

# Validate .goreleaser.yaml without building anything.
release-check:
    goreleaser check

# Fast checks for the Go CLI: the golden example, list output, and kubectl
# parsing. No cluster needed: every cluster-facing call goes through a fake.
test-go:
    go vet ./...
    go test ./...

# Render checks for CPU, GPU, ingress, sidecars, docker, persistence, and empty resources
lint: syntax
    helm lint charts/kiseki --set ssh.authorizedKey=test
    helm template test charts/kiseki --set ssh.authorizedKey=test >/dev/null
    helm template test charts/kiseki --set ssh.authorizedKey=test --set resources=null >/dev/null
    helm template test charts/kiseki --set ssh.authorizedKey=test --set gpu=null >/dev/null
    helm template test charts/kiseki --set ssh.authorizedKey=test --set gpu.enabled=true >/dev/null
    helm template test charts/kiseki --set ssh.authorizedKey=test --set gpu.enabled=true --set resources=null >/dev/null
    helm template test charts/kiseki --set ssh.authorizedKey=test --set gpu.enabled=true --set 'resources.limits.nvidia\.com/gpu=5' | grep -q 'nvidia.com/gpu: 5'
    ! helm template test charts/kiseki --set ssh.authorizedKey=test --set gpu.enabled=true --set gpu.count=0 >/dev/null 2>&1
    # dotfiles bootstrap is on by default and can be turned off
    helm template test charts/kiseki --set ssh.authorizedKey=test | grep -q 'name: KISEKI_DOTS_REPO'
    ! helm template test charts/kiseki --set ssh.authorizedKey=test --set dots.enabled=false | grep -q 'name: KISEKI_DOTS_REPO'
    ! helm template test charts/kiseki --set ssh.authorizedKey=test --set dots.repo= >/dev/null 2>&1
    # shared download cache: mounted and exported, off with the switch, refused
    # without an export, and never rendered when dots are disabled (kind has no
    # storage network to mount from)
    helm template test charts/kiseki --set ssh.authorizedKey=test | grep -q 'name: DOTS_CACHE_DIR'
    helm template test charts/kiseki --set ssh.authorizedKey=test | grep -q 'path: "/mnt/data/k8s/workspace/cache"'
    ! helm template test charts/kiseki --set ssh.authorizedKey=test --set dots.cache.enabled=false | grep -q 'name: DOTS_CACHE_DIR'
    ! helm template test charts/kiseki --set ssh.authorizedKey=test --set dots.enabled=false | grep -q 'name: dots-cache'
    ! helm template test charts/kiseki --set ssh.authorizedKey=test --set dots.cache.server= >/dev/null 2>&1
    ! helm template test charts/kiseki --set ssh.authorizedKey=test --set dots.cache.path= >/dev/null 2>&1
    ! helm template test charts/kiseki --set ssh.authorizedKey=test --set dots.cache.mountPath= >/dev/null 2>&1
    # bootstrap wall-clock cap is exported
    helm template test charts/kiseki --set ssh.authorizedKey=test | grep -q 'name: KISEKI_DOTS_TIMEOUT'
    helm template test charts/kiseki --set ssh.authorizedKey=test --set dots.timeout=120 | grep -q 'value: "120"'
    # provisioning installs the stable forwarded-agent path (ssh-rc + profile)
    helm template test charts/kiseki --set ssh.authorizedKey=test | grep -q '30-kiseki-agent.sh'
    helm template test charts/kiseki --set ssh.authorizedKey=test --set dots.timeout=0 | grep -q 'value: "0"'
    ! helm template test charts/kiseki --set ssh.authorizedKey=test --set dots.timeout=abc >/dev/null 2>&1
    ! helm template test charts/kiseki --set ssh.authorizedKey=test --set dots.timeout=-5 >/dev/null 2>&1
    # the default image carries the prerequisites
    helm template test charts/kiseki --set ssh.authorizedKey=test | grep -q 'image: "{{registry}}:{{image_tag}}"'
    ! helm template test charts/kiseki --set ssh.authorizedKey=test --set-json 'extraVolumes=[{"name":"dots-cache","emptyDir":{}}]' >/dev/null 2>&1
    # the image the Justfile builds must be the one the chart deploys, or a rebuild
    # publishes a tag nothing references (pullPolicy IfNotPresent hides the drift)
    grep -qx '  tag: "{{image_tag}}"' charts/kiseki/values.yaml
    # scheduling: the control-plane toleration is on by default, and removable
    helm template test charts/kiseki --set ssh.authorizedKey=test | grep -q 'node-role.kubernetes.io/control-plane'
    ! helm template test charts/kiseki --set ssh.authorizedKey=test --set tolerations=null | grep -q 'tolerations:'
    ! helm template test charts/kiseki --set ssh.authorizedKey=test --set-json 'tolerations={"a":1}' >/dev/null 2>&1
    # ingress: host required, ssh port rejected, TLS annotation rendered
    helm template test charts/kiseki --set ssh.authorizedKey=test --set ingress.enabled=true --set ingress.host=app.example.com --set ingress.port=3000 | grep -q 'cert-manager.io/cluster-issuer: letsencrypt-cloudflare'
    ! helm template test charts/kiseki --set ssh.authorizedKey=test --set ingress.enabled=true --set ingress.host=app.example.com --set ingress.tls=false | grep -q 'cert-manager.io/cluster-issuer'
    ! helm template test charts/kiseki --set ssh.authorizedKey=test --set ingress.enabled=true >/dev/null 2>&1
    ! helm template test charts/kiseki --set ssh.authorizedKey=test --set ingress.enabled=true --set ingress.host=app.example.com --set ingress.port=22 >/dev/null 2>&1
    # sidecars and dind
    helm template test charts/kiseki --set ssh.authorizedKey=test --set-json 'extraContainers=[{"name":"redis","image":"redis:7-alpine","ports":[{"name":"redis","containerPort":6379}]}]' | grep -q 'name: redis'
    helm template test charts/kiseki --set ssh.authorizedKey=test --set docker.enabled=true | grep -q 'privileged: true'
    # SSH endpoint: an ssh-only LoadBalancer Service whose address decides the
    # transport; off with lb.enabled=false, no source filter when the list is empty
    helm template test charts/kiseki --set ssh.authorizedKey=test | awk '/name: test-ssh$/{f=1} f{print} f&&/^---/{exit}' | grep -q 'type: LoadBalancer'
    helm template test charts/kiseki --set ssh.authorizedKey=test | awk '/name: test-ssh$/{f=1} f{print} f&&/^---/{exit}' | grep -q 'loadBalancerSourceRanges:'
    [ "$(helm template test charts/kiseki --set ssh.authorizedKey=test --set ingress.enabled=true --set ingress.host=app.example.com | grep -c 'type: LoadBalancer' || true)" = 1 ]
    ! helm template test charts/kiseki --set ssh.authorizedKey=test --set-json 'ssh.lb.sourceRanges=[]' | grep -q 'loadBalancerSourceRanges:'
    ! helm template test charts/kiseki --set ssh.authorizedKey=test --set ssh.lb.enabled=false | grep -q 'name: test-ssh$'
    @./scripts/kiseki.sh ssh 2>&1 | grep -q 'Usage: kiseki ssh'
    @./scripts/kiseki.sh ssh-config --nope 2>&1 | grep -q 'Unknown flag: --nope'
    @./scripts/kiseki.sh ssh-config extra 2>&1 | grep -q 'Unexpected argument: extra'
    # help topics and zsh completion
    ./scripts/kiseki.sh create --help 2>&1 | grep -q '^Usage: kiseki create'
    ./scripts/kiseki.sh help create 2>&1 | grep -q -- '--persistence-size'
    ./scripts/kiseki.sh list -h 2>&1 | grep -q '^Usage: kiseki list'
    ./scripts/kiseki.sh destroy --help 2>&1 | grep -q '^Usage: kiseki destroy'
    ./scripts/kiseki.sh completion zsh 2>&1 | head -n 1 | grep -q '^#compdef kiseki'
    ./scripts/kiseki.sh completion bash 2>&1 | grep -q 'Usage: kiseki completion zsh'
    ./scripts/kiseki.sh create --help 2>&1 | grep -q -- '--ssh-key PATH.*repeat'
    grep -q 'env_client_key_fetch' scripts/kiseki.d/manage.sh
    grep -q 'client-key' scripts/kiseki.d/create.sh
    grep -q 'get-contexts -o name' scripts/kiseki.d/manage.sh
    # herdr-core integration: create/destroy drive hc when it is on PATH
    grep -q 'hc machine add' scripts/kiseki.d/lib.sh
    grep -q 'herdr_machine_add "\$name"' scripts/kiseki.d/create.sh
    grep -q 'herdr_machine_rm "\$name"' scripts/kiseki.d/manage.sh
    grep -q 'herdr_machine_sync "\$names"' scripts/kiseki.d/manage.sh
    # dind binds the pod loopback only — never the wildcard address
    helm template test charts/kiseki --set ssh.authorizedKey=test --set docker.enabled=true | grep -q -- '--host=tcp://127.0.0.1:2375'
    ! helm template test charts/kiseki --set ssh.authorizedKey=test --set docker.enabled=true | grep -q '0.0.0.0:2375'
    ! helm template test charts/kiseki --set ssh.authorizedKey=test --set docker.enabled=true | grep -q 'DOCKER_TLS_CERTDIR'
    # debugger capability is opt-in: the default pod must still be able to run
    # under the baseline Pod Security level
    ! helm template test charts/kiseki --set ssh.authorizedKey=test | grep -q 'SYS_PTRACE'
    helm template test charts/kiseki --set ssh.authorizedKey=test --set ptrace.enabled=true | grep -q 'add: \["SYS_PTRACE"\]'
    ! helm template test charts/kiseki --set ssh.authorizedKey=test --set-json 'extraContainers=[{"name":"docker","image":"x"}]' >/dev/null 2>&1
    ! helm template test charts/kiseki --set ssh.authorizedKey=test --set-json 'extraContainers=[{"name":"redis"}]' >/dev/null 2>&1
    # per-env secrets: an ESO ExternalSecret only on the opt-in, keyed
    # envs/<name> relative to the store mount, with the pod gated on the Secret
    ! helm template test charts/kiseki --set ssh.authorizedKey=test | grep -q 'kind: ExternalSecret'
    helm template test charts/kiseki --set ssh.authorizedKey=test --set secrets.eso.enabled=true | grep -q 'kind: ExternalSecret'
    helm template test charts/kiseki --set ssh.authorizedKey=test --set secrets.eso.enabled=true | grep -q 'key: "envs/test"'
    helm template test charts/kiseki --set ssh.authorizedKey=test --set secrets.eso.enabled=true --set secrets.eso.key=envs/other | grep -q 'key: "envs/other"'
    helm template test charts/kiseki --set ssh.authorizedKey=test --set secrets.eso.enabled=true | grep -q 'envFrom:'
    helm template test charts/kiseki --set ssh.authorizedKey=test --set secrets.eso.enabled=true | grep -q 'secretName: test-env'
    ! helm template test charts/kiseki --set ssh.authorizedKey=test --set secrets.eso.enabled=true | grep -q 'optional: false'
    ! helm template test charts/kiseki --set ssh.authorizedKey=test --set secrets.eso.enabled=true --set secrets.eso.store= >/dev/null 2>&1
    ! helm template test charts/kiseki --set ssh.authorizedKey=test --set secrets.eso.enabled=true --set-json 'extraVolumes=[{"name":"env-secrets","emptyDir":{}}]' >/dev/null 2>&1
    # volumes, init containers, and the sidecar wait list
    helm template test charts/kiseki --set ssh.authorizedKey=test -f examples/extraSVC.yaml | grep -q 'KISEKI_WAIT_PORTS'
    helm template test charts/kiseki --set ssh.authorizedKey=test -f examples/extraSVC.yaml | grep -q 'initContainers:'
    ! helm template test charts/kiseki --set ssh.authorizedKey=test --set-json 'extraVolumes=[{"name":"data","emptyDir":{}}]' >/dev/null 2>&1
    ! helm template test charts/kiseki --set ssh.authorizedKey=test --set-json 'extraVolumes=[{"name":"a","emptyDir":{}},{"name":"a","emptyDir":{}}]' >/dev/null 2>&1
    # persistence: the claim is the home directory, not /data
    helm template test charts/kiseki --set ssh.authorizedKey=test --set storage.enabled=true | grep -q 'mountPath: /root'
    helm template test charts/kiseki --set ssh.authorizedKey=test --set storage.enabled=true --set storage.size=20Gi | grep -q 'storage: 20Gi'
    ! helm template test charts/kiseki --set ssh.authorizedKey=test --set storage.enabled=true | grep -q 'mountPath: /data'
    @./scripts/kiseki.sh create x --persistence-size nope 2>&1 | grep -q 'Invalid --persistence-size'
    @./scripts/kiseki.sh create x --storage-class 'Bad_Class' 2>&1 | grep -q 'Invalid --storage-class'
    # the committed example must match the generator
    diff <(./scripts/kiseki.sh example) examples/extraSVC.yaml
    # CLI validation fails before it touches a cluster. The expected message is
    # part of the assertion: "exits non-zero" would also pass when kubectl or
    # ssh is missing, which is exactly the mistake this check exists to catch.
    @./scripts/kiseki.sh create x --address app.example.com 2>&1 | grep -q 'must be given together'
    @./scripts/kiseki.sh create x --port 3000 2>&1 | grep -q 'must be given together'
    @./scripts/kiseki.sh create x --address app.example.com --port 22 2>&1 | grep -q 'reserved for ssh'
    @./scripts/kiseki.sh create x --address not-a-host --port 3000 2>&1 | grep -q 'Invalid --address'
    # installer round trip in a throwaway bin directory
    tmp=$(mktemp -d) && ./scripts/install.sh --bindir "$tmp" >/dev/null && "$tmp/kiseki" --help >/dev/null && ./scripts/install.sh --uninstall --bindir "$tmp" >/dev/null && [ ! -e "$tmp/kiseki" ] && rm -rf "$tmp"

# Install the CLI into ~/.local/bin (override with PREFIX or --bindir)
install:
    ./scripts/install.sh

# Regenerate the committed sidecar example
example:
    ./scripts/kiseki.sh example --output examples/extraSVC.yaml

# Smoke test: fresh kind cluster -> create env -> ssh -> destroy env
# KISEKI_TEST_ARGS adds create flags, e.g. '--set dots.enabled=false' to skip the
# dotfiles bootstrap (CI does: the bootstrap needs GitHub and more memory than a
# one-gigabyte environment has).
test: lint
    ./scripts/create-cluster.sh
    ./scripts/kiseki.sh create test --cpu 1 --memory 1Gi --ssh-key "$HOME/.ssh/id_ed25519.pub" --context kind-kiseki-test-cluster ${KISEKI_TEST_ARGS:-}
    ssh -o BatchMode=yes -o ConnectTimeout=15 kiseki-test 'echo smoke-ok'
    ./scripts/kiseki.sh destroy test -f

# GPU smoke test: fresh nvkind cluster -> GPU env -> nvidia-smi -> destroy env
test-gpu: lint
    ./scripts/test-gpu.sh
