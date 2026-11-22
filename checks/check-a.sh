#!/usr/bin/env bash
# check-a.sh: scores Mock Exam A (Tasks 1-15) against every ✅ check in the doc.
#   bash check-a.sh          # all tasks
#   bash check-a.sh 4 13     # only Tasks 4 and 13
set -u
PASS=0; TOTAL=0; TP=0; TT=0
G=$'\033[32m'; R=$'\033[31m'; B=$'\033[1m'; N=$'\033[0m'

check() { local d=$1; shift; TOTAL=$((TOTAL + 1)); TT=$((TT + 1))
  if "$@" >/dev/null 2>&1; then PASS=$((PASS + 1)); TP=$((TP + 1)); echo "   ${G}✔${N} $d"
  else echo "   ${R}✘${N} $d"; fi; }
task() { TP=0; TT=0; echo; echo "${B}Task $1 · $2${N}"; }
done_task() { echo "   → $TP/$TT"; }
eq()  { [ "$1" = "$2" ]; }
has() { printf '%s' "$1" | grep -qE -- "$2"; }
not() { ! "$@"; }
no_res() { [ -z "$1" ] || [ "$1" = "{}" ]; }
eqn() { [ -n "$1" ] && [ "$1" = "$2" ]; }                        # equal AND not empty
denied_exec() { local ns=$1 pod=$2; shift 2                       # Pod is Running, but the command fails
  [ "$(jp "$ns" "po/$pod" '{.status.phase}')" = Running ] && ! kubectl -n "$ns" exec "$pod" -- "$@"; }
cannot() { local ns=$1 sa=$2; shift 2                             # ServiceAccount exists, but lacks the permission
  kubectl -n "$ns" get sa "$sa" && ! kubectl auth can-i "$@" -n "$ns" --as="system:serviceaccount:$ns:$sa"; }
jp()  { kubectl -n "$1" get "$2" -o jsonpath="$3" 2>/dev/null; }
readf() { cat "$1" 2>/dev/null | tr -d '[:space:]'; }
exists() { kubectl -n "$1" get "$2" >/dev/null 2>&1; }
img_exists() { podman image exists "$1" 2>/dev/null || docker image inspect "$1" >/dev/null 2>&1; }
img_run() { if podman image exists "$1" 2>/dev/null; then podman run --rm "$@"; else docker run --rm "$@"; fi; }
ready_eps() { kubectl -n "$1" get endpointslices -l kubernetes.io/service-name="$2" \
  -o jsonpath='{range .items[*].endpoints[*]}{.conditions.ready}{"\n"}{end}' 2>/dev/null | grep -c true; }
want() { [ ${#ONLY[@]} -eq 0 ] && return 0; for t in "${ONLY[@]}"; do [ "$t" = "$1" ] && return 0; done; return 1; }
ONLY=("$@")
M=~/ckad-mock

if want 1; then task 1 "Native sidecar log shipper (mars)"
  check "log-pod is Running and Ready" eq "$(jp mars po/log-pod '{.status.phase}/{.status.conditions[?(@.type=="Ready")].status}')" "Running/True"
  check "container 'app' exists" eq "$(jp mars po/log-pod '{.spec.containers[?(@.name=="app")].name}')" app
  check "shipper is an init container with restartPolicy: Always" eq "$(jp mars po/log-pod '{.spec.initContainers[?(@.name=="shipper")].restartPolicy}')" Always
  check "emptyDir volume 'logs' exists" has "$(jp mars po/log-pod '{.spec.volumes[?(@.name=="logs")].emptyDir}')" '.'
  check "shipper logs show timestamps" has "$(kubectl -n mars logs log-pod -c shipper --tail=2 2>/dev/null)" ':[0-9]{2}:'
  done_task; fi

if want 2; then task 2 "Init container prepares content (mars)"
  check "cfg-web has 2 Ready replicas" eq "$(jp mars deploy/cfg-web '{.status.readyReplicas}')" 2
  check "init container 'seed' exists" has "$(jp mars deploy/cfg-web '{.spec.template.spec.initContainers[*].name}')" '(^| )seed( |$)'
  check "nginx serves <h1>init ok</h1>" has "$(kubectl -n mars exec deploy/cfg-web -- wget -qO- localhost 2>/dev/null)" 'init ok'
  done_task; fi

if want 3; then task 3 "Build and export an image"
  check "image localhost/mock-app:v1 exists" img_exists localhost/mock-app:v1
  check "mock-app-v1.tar is an image archive" has "$(tar -tf $M/mock-app-v1.tar 2>/dev/null)" 'manifest.json|index.json'
  check "image prints 'mock-app v1'" has "$(img_run localhost/mock-app:v1 cat /msg 2>/dev/null)" 'mock-app v1'
  done_task; fi

if want 4; then task 4 "Rolling update, failure and rollback (venus)"
  check "shop runs nginx:1.27-alpine" eq "$(jp venus deploy/shop '{.spec.template.spec.containers[0].image}')" nginx:1.27-alpine
  check "4/4 replicas Ready and updated on nginx:1.27-alpine" eq "$(jp venus deploy/shop '{.status.readyReplicas}/{.status.updatedReplicas}/{.spec.template.spec.containers[0].image}')" "4/4/nginx:1.27-alpine"
  check "strategy maxSurge 1, maxUnavailable 0" eq "$(jp venus deploy/shop '{.spec.strategy.rollingUpdate.maxSurge}/{.spec.strategy.rollingUpdate.maxUnavailable}')" "1/0"
  check "history shows 'upgrade to 1.27'" has "$(kubectl -n venus rollout history deploy shop 2>/dev/null)" 'upgrade to 1.27'
  check "shop-revision.txt holds the current revision" eqn "$(readf $M/shop-revision.txt)" "$(jp venus deploy/shop '{.metadata.annotations.deployment\.kubernetes\.io/revision}')"
  done_task; fi

if want 5; then task 5 "Canary release (venus)"
  v2_eps() { exists venus deploy/frontend-v2 && [ "$(ready_eps venus frontend)" = 5 ]; }
  v2_svc_same() { exists venus deploy/frontend-v2 && [ "$(jp venus svc/frontend '{.spec.selector}')" = '{"app":"frontend"}' ]; }
  check "Service frontend has 5 ready endpoints (with frontend-v2 created)" v2_eps
  check "frontend-v2 has 1 Ready Pod on nginx:1.27-alpine" eq "$(jp venus deploy/frontend-v2 '{.status.readyReplicas}/{.spec.template.spec.containers[0].image}')" "1/nginx:1.27-alpine"
  check "frontend-v1 has 4 Ready Pods" eq "$(jp venus deploy/frontend-v1 '{.status.readyReplicas}')" 4
  sel=$(kubectl -n venus get deploy frontend-v2 -o json 2>/dev/null | jq -r '.spec.selector.matchLabels|to_entries|map("\(.key)=\(.value)")|join(",")' 2>/dev/null)
  check "frontend-v2's selector matches only its own Pod" eq "$( [ -n "$sel" ] && kubectl -n venus get po -l "$sel" --no-headers 2>/dev/null | wc -l)" 1
  check "Service frontend unchanged (selector app=frontend)" v2_svc_same
  done_task; fi

if want 6; then task 6 "Helm release lifecycle (helm-ns)"
  check "only release web-rel exists" eq "$(helm -n helm-ns list -q 2>/dev/null | tr '\n' ' ')" "web-rel "
  check "web-rel is at revision 2" eq "$(helm -n helm-ns list -o json 2>/dev/null | jq -r '.[] | select(.name=="web-rel") | .revision')" 2
  check "values: replicaCount=2, service.type=NodePort, image.tag=1.27-alpine" eq "$(helm -n helm-ns get values web-rel -o json 2>/dev/null | jq -r '"\(.replicaCount)/\(.service.type)/\(.image.tag)"')" "2/NodePort/1.27-alpine"
  check "2 Pods Ready on nginx:1.27-alpine" eq "$(kubectl -n helm-ns get deploy -l app.kubernetes.io/instance=web-rel -o jsonpath='{.items[0].status.readyReplicas}/{.items[0].spec.template.spec.containers[0].image}' 2>/dev/null)" "2/nginx:1.27-alpine"
  check "Service type is NodePort" eq "$(kubectl -n helm-ns get svc -l app.kubernetes.io/instance=web-rel -o jsonpath='{.items[0].spec.type}' 2>/dev/null)" NodePort
  check "helm-list.txt contains web-rel" grep -q web-rel $M/helm-list.txt
  done_task; fi

if want 7; then task 7 "Add probes (jupiter)"
  c='.spec.template.spec.containers[0]'
  check "readiness: GET / on 80, delay 5, period 10" eq "$(jp jupiter deploy/probe-app "{$c.readinessProbe.httpGet.path}/{$c.readinessProbe.httpGet.port}/{$c.readinessProbe.initialDelaySeconds}/{$c.readinessProbe.periodSeconds}")" "//80/5/10"
  check "liveness: TCP 80, period 15, failureThreshold 3" eq "$(jp jupiter deploy/probe-app "{$c.livenessProbe.tcpSocket.port}/{$c.livenessProbe.periodSeconds}/{$c.livenessProbe.failureThreshold}")" "80/15/3"
  probes_rolled() { [ -n "$(jp jupiter deploy/probe-app "{$c.readinessProbe}")" ] && [ -n "$(jp jupiter deploy/probe-app "{$c.livenessProbe}")" ] \
    && [ "$(jp jupiter deploy/probe-app '{.status.readyReplicas}/{.status.updatedReplicas}')" = "$(jp jupiter deploy/probe-app '{.spec.replicas}/{.spec.replicas}')" ]; }
  check "rollout with probes complete, all Pods Ready" probes_rolled
  done_task; fi

if want 8; then task 8 "Debug a crashing app (jupiter)"
  check "broken-api.log has the FATAL line" grep -q 'FATAL: DB_HOST not set' $M/broken-api.log
  check "broken-api-exit.txt is 3" eq "$(readf $M/broken-api-exit.txt)" 3
  check "envFrom loads ConfigMap api-config" has "$(jp jupiter deploy/broken-api '{.spec.template.spec.containers[0].envFrom[*].configMapRef.name}')" 'api-config'
  api_same() { has "$(jp jupiter deploy/broken-api '{.spec.template.spec.containers[0].envFrom[*].configMapRef.name}')" 'api-config' \
    && has "$(jp jupiter deploy/broken-api '{.spec.template.spec.containers[0].image} {.spec.template.spec.containers[0].command}')" '^busybox:1.36 .*FATAL'; }
  check "image and command unchanged (after the fix)" api_same
  check "Pod Ready with 0 restarts" eq "$(kubectl -n jupiter get po -l app=broken-api --field-selector=status.phase=Running -o jsonpath='{.items[0].status.containerStatuses[0].ready}/{.items[0].status.containerStatuses[0].restartCount}' 2>/dev/null)" "true/0"
  check "logs show 'connected to db.jupiter.svc'" has "$(kubectl -n jupiter logs deploy/broken-api 2>/dev/null)" 'connected to db.jupiter.svc'
  done_task; fi

if want 9; then task 9 "ConfigMap and Secret consumption (saturn)"
  envs=$(kubectl -n saturn exec cfg-pod -- env 2>/dev/null)
  check "APP_MODE=prod" has "$envs" '^APP_MODE=prod$'
  check "DB_PASS=s3cr3t and DB_USER=app" has "$(printf '%s\n' "$envs" | grep -E '^DB_(PASS|USER)=' | sort | tr '\n' ' ')" '^DB_PASS=s3cr3t DB_USER=app $'
  check "/etc/app/LOG_LEVEL is 'info'" eq "$(kubectl -n saturn exec cfg-pod -- cat /etc/app/LOG_LEVEL 2>/dev/null)" info
  check "/etc/app mount is read-only" eq "$(jp saturn po/cfg-pod '{.spec.containers[0].volumeMounts[?(@.mountPath=="/etc/app")].readOnly}')" true
  done_task; fi

if want 10; then task 10 "Harden a Pod (saturn)"
  idout=$(kubectl -n saturn exec secure-pod -- id 2>/dev/null)
  check "uid=1000 gid=3000 with group 2000" has "$idout" 'uid=1000.*gid=3000.*2000'
  check "touch /test fails" denied_exec saturn secure-pod touch /test
  check "touch /tmp/ok works" kubectl -n saturn exec secure-pod -- touch /tmp/ok
  check "capabilities drop ALL" has "$(jp saturn po/secure-pod '{.spec.containers[0].securityContext.capabilities.drop}')" 'ALL'
  check "allowPrivilegeEscalation false, readOnlyRootFilesystem true" eq "$(jp saturn po/secure-pod '{.spec.containers[0].securityContext.allowPrivilegeEscalation}/{.spec.containers[0].securityContext.readOnlyRootFilesystem}')" "false/true"
  done_task; fi

if want 11; then task 11 "ServiceAccount and RBAC (saturn)"
  sa=system:serviceaccount:saturn:pod-reader-sa
  check "can list pods" kubectl auth can-i list pods -n saturn --as=$sa
  check "can get pods/log" kubectl auth can-i get pods/log -n saturn --as=$sa
  check "cannot delete pods" cannot saturn pod-reader-sa delete pods
  check "Role pod-reader and RoleBinding pod-reader-rb exist" kubectl -n saturn get role/pod-reader rolebinding/pod-reader-rb
  check "reader runs as pod-reader-sa and is Ready" eq "$(jp saturn deploy/reader '{.spec.template.spec.serviceAccountName}/{.status.readyReplicas}')" "pod-reader-sa/1"
  done_task; fi

if want 12; then task 12 "Pods blocked by a quota (quota-ns)"
  check "filler is 2/2 Ready" eq "$(jp quota-ns deploy/filler '{.status.readyReplicas}')" 2
  r=$(jp quota-ns deploy/filler '{.spec.template.spec.containers[0].resources}')
  filler_unchanged() { exists quota-ns limitrange/defaults && exists quota-ns deploy/filler && no_res "$r"; }
  check "filler's spec unchanged (after adding the LimitRange)" filler_unchanged
  check "LimitRange defaults: 100m/64Mi requests, 200m/128Mi limits" eq "$(jp quota-ns limitrange/defaults '{.spec.limits[0].defaultRequest.cpu}/{.spec.limits[0].defaultRequest.memory}/{.spec.limits[0].default.cpu}/{.spec.limits[0].default.memory}')" "100m/64Mi/200m/128Mi"
  check "quota-used.txt matches the quota's used requests.cpu" eqn "$(readf $M/quota-used.txt)" "$(jp quota-ns resourcequota/team-quota '{.status.used.requests\.cpu}')"
  done_task; fi

if want 13; then task 13 "Protect the database tier (netpol)"
  check "NetworkPolicy db-allow-backend exists" kubectl -n netpol get netpol db-allow-backend
  with_pol() { exists netpol netpol/db-allow-backend && "$@"; }
  check "backend reaches db-svc (with the policy)" with_pol kubectl -n netpol exec backend -- wget -qO- -T 3 db-svc
  check "frontend is blocked from db-svc" with_pol denied_exec netpol frontend wget -qO- -T 3 db-svc
  check "frontend still reaches backend by Pod IP (with the policy)" with_pol kubectl -n netpol exec frontend -- wget -qO- -T 3 "$(jp netpol po/backend '{.status.podIP}')"
  done_task; fi

if want 14; then task 14 "Path-based Ingress (web-ing)"
  MIP=$(minikube -p ckad ip 2>/dev/null)
  curlh() { if [ -n "$MIP" ]; then curl -s -m 5 --resolve "mock.local:80:$MIP" "http://mock.local$1"; else curl -s -m 5 "http://mock.local$1"; fi; }
  check "Ingress 'paths' uses IngressClass nginx" eq "$(jp web-ing ingress/paths '{.spec.ingressClassName}')" nginx
  check "mock.local/a returns app-a" has "$(curlh /a)" 'app-a'
  check "mock.local/b returns app-b" has "$(curlh /b)" 'app-b'
  done_task; fi

if want 15; then task 15 "Repair a Service (orbit)"
  check "api-svc has 2 ready endpoints" eq "$(ready_eps orbit api-svc)" 2
  check "api-svc serves the nginx page" has "$(kubectl -n orbit exec deploy/api -- wget -qO- -T 3 api-svc 2>/dev/null)" 'Welcome to nginx'
  api_unchanged() { [ "$(ready_eps orbit api-svc)" = 2 ] && [ "$(jp orbit deploy/api '{.spec.replicas}/{.spec.selector.matchLabels.app}/{.spec.template.spec.containers[0].image}')" = "2/api-server/nginx:1.27-alpine" ]; }
  check "Deployment api unchanged (after the fix)" api_unchanged
  done_task; fi

echo
PCT=$(( TOTAL > 0 ? PASS * 100 / TOTAL : 0 ))
if [ $PCT -ge 66 ]; then COL=$G; else COL=$R; fi
echo "${B}Score: ${COL}$PASS/$TOTAL checks ($PCT%)${N}${B} · pass mark 66%${N}"
