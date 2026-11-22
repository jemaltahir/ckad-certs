#!/usr/bin/env bash
# ckad-mock-seed.sh: creates every pre-existing resource the 30 mock tasks expect.
# Run once on a fresh cluster. Re-running is mostly safe (Task 21 history grows).
set -euo pipefail
M=~/ckad-mock
DO="--dry-run=client -o yaml"
ap() { kubectl apply -f - >/dev/null; }
mkdir -p $M/image $M/charts $M/kustomize/base $M/legacy $M/secrets

for ns in mars venus helm-ns jupiter saturn quota-ns netpol web-ing orbit \
          pluto mercury prod-kz legacy metrics-ns neptune netpol-b; do
  kubectl create ns $ns $DO | ap
done

# Task 3: image build context
cat > $M/image/Dockerfile <<'EOF'
FROM busybox:1.36
RUN echo "mock-app v1" > /msg
CMD ["sh", "-c", "cat /msg && sleep 3600"]
EOF

# Task 4: Deployment to update
kubectl -n venus create deploy shop --image=nginx:1.25-alpine --replicas=4 $DO | ap

# Task 5: canary base
ap <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata: {name: frontend-v1, namespace: venus}
spec:
  replicas: 5
  selector: {matchLabels: {app: frontend, version: v1}}
  template:
    metadata: {labels: {app: frontend, version: v1}}
    spec:
      containers: [{name: nginx, image: "nginx:1.25-alpine", ports: [{containerPort: 80}]}]
---
apiVersion: v1
kind: Service
metadata: {name: frontend, namespace: venus}
spec:
  selector: {app: frontend}
  ports: [{port: 80, targetPort: 80}]
EOF

# Task 6: local Helm chart + an old release to remove
if command -v helm >/dev/null; then
  [ -d $M/charts/webapp ] || helm create $M/charts/webapp >/dev/null
  helm upgrade --install old-rel $M/charts/webapp -n helm-ns >/dev/null
else
  echo "helm not found: skipping Task 6 seed"
fi

# Task 7: Deployment without probes
kubectl -n jupiter create deploy probe-app --image=nginx:1.27-alpine --port=80 $DO | ap

# Task 8: crashing Deployment + the ConfigMap it should use
ap <<'EOF'
apiVersion: v1
kind: ConfigMap
metadata: {name: api-config, namespace: jupiter}
data: {DB_HOST: "db.jupiter.svc", DB_PORT: "5432"}
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: broken-api, namespace: jupiter}
spec:
  replicas: 1
  selector: {matchLabels: {app: broken-api}}
  template:
    metadata: {labels: {app: broken-api}}
    spec:
      containers:
      - name: api
        image: busybox:1.36
        command: ["sh", "-c", "if [ -z \"$DB_HOST\" ]; then echo 'FATAL: DB_HOST not set'; exit 3; fi; echo connected to $DB_HOST; sleep 3600"]
EOF

# Task 12: quota that demands requests/limits + a Deployment it blocks
ap <<'EOF'
apiVersion: v1
kind: ResourceQuota
metadata: {name: team-quota, namespace: quota-ns}
spec:
  hard: {requests.cpu: "1", requests.memory: 1Gi, limits.cpu: "2", limits.memory: 2Gi, pods: "5"}
EOF
kubectl -n quota-ns create deploy filler --image=nginx:1.27-alpine --replicas=2 $DO | ap

# Task 13: three tiers
for r in frontend backend db; do
  kubectl -n netpol run $r --image=nginx:1.27-alpine --labels=role=$r --port=80 $DO | ap
done
kubectl -n netpol wait --for=condition=Ready pod/db --timeout=120s >/dev/null
kubectl -n netpol expose pod db --name=db-svc --port=80 $DO | ap

# Task 14: two backends with different replies
for x in a b; do
  kubectl -n web-ing create deploy app-$x --image=hashicorp/http-echo:1.0 $DO \
    -- /http-echo -text=app-$x -listen=:8080 | ap
  kubectl -n web-ing expose deploy app-$x --name=svc-$x --port=80 --target-port=8080 $DO | ap
done

# Task 15: broken Service  + Task 30: Deployment with a named port
ap <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata: {name: api, namespace: orbit}
spec:
  replicas: 2
  selector: {matchLabels: {app: api-server}}
  template:
    metadata: {labels: {app: api-server, tier: backend}}
    spec:
      containers: [{name: api, image: "nginx:1.27-alpine", ports: [{containerPort: 80, name: web}]}]
---
apiVersion: v1
kind: Service
metadata: {name: api-svc, namespace: orbit}
spec:
  selector: {app: api}
  ports: [{port: 80, targetPort: 8080}]
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: portal, namespace: orbit}
spec:
  replicas: 2
  selector: {matchLabels: {app: portal}}
  template:
    metadata: {labels: {app: portal}}
    spec:
      containers: [{name: web, image: "nginx:1.27-alpine", ports: [{containerPort: 80, name: http}]}]
EOF

# Task 19: blue/green
ap <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata: {name: app-blue, namespace: mercury}
spec:
  replicas: 3
  selector: {matchLabels: {app: web, version: blue}}
  template:
    metadata: {labels: {app: web, version: blue}}
    spec:
      containers: [{name: nginx, image: "nginx:1.25-alpine", ports: [{containerPort: 80}]}]
---
apiVersion: v1
kind: Service
metadata: {name: app, namespace: mercury}
spec:
  selector: {app: web, version: blue}
  ports: [{port: 80, targetPort: 80}]
EOF

# Task 20: kustomize base
cat > $M/kustomize/base/deployment.yaml <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: shop-api
spec:
  replicas: 1
  selector:
    matchLabels:
      app: shop-api
  template:
    metadata:
      labels:
        app: shop-api
    spec:
      containers:
      - name: api
        image: nginx:1.25-alpine
        ports:
        - containerPort: 80
EOF
cat > $M/kustomize/base/service.yaml <<'EOF'
apiVersion: v1
kind: Service
metadata:
  name: shop-api
spec:
  selector:
    app: shop-api
  ports:
  - port: 80
    targetPort: 80
EOF
cat > $M/kustomize/base/kustomization.yaml <<'EOF'
resources:
- deployment.yaml
- service.yaml
EOF

# Task 21: Deployment with three revisions
kubectl -n mercury create deploy catalog --image=nginx:1.25-alpine --replicas=2 $DO | ap
kubectl -n mercury annotate deploy catalog kubernetes.io/change-cause="v1.25" --overwrite >/dev/null
kubectl -n mercury rollout status deploy catalog --timeout=180s >/dev/null
for t in 1.26 1.27; do
  kubectl -n mercury set image deploy/catalog nginx=nginx:$t-alpine >/dev/null
  kubectl -n mercury annotate deploy catalog kubernetes.io/change-cause="v$t" --overwrite >/dev/null
  kubectl -n mercury rollout status deploy catalog --timeout=180s >/dev/null
done

# Task 22: legacy manifest + its backend
cat > $M/legacy/old-ingress.yaml <<'EOF'
apiVersion: networking.k8s.io/v1beta1
kind: Ingress
metadata:
  name: legacy-ing
  namespace: legacy
spec:
  rules:
  - host: legacy.local
    http:
      paths:
      - path: /
        backend:
          serviceName: legacy-svc
          servicePort: 80
EOF
kubectl -n legacy create deploy legacy-app --image=nginx:1.27-alpine $DO | ap
kubectl -n legacy expose deploy legacy-app --name=legacy-svc --port=80 $DO | ap

# Task 23: three workers, one burns CPU  + Task 24: shell-less Pod
kubectl -n metrics-ns run worker-1 --image=busybox:1.36 $DO -- sleep 3600 | ap
kubectl -n metrics-ns run worker-2 --image=busybox:1.36 $DO -- sh -c 'while true; do :; done' | ap
kubectl -n metrics-ns run worker-3 --image=busybox:1.36 $DO -- sleep 3600 | ap
kubectl -n metrics-ns run sealed --image=registry.k8s.io/pause:3.9 $DO | ap

# Task 25: credential files
printf 'admin' > $M/secrets/user
printf 'Pa55w0rd!' > $M/secrets/pass

# Task 26: CRD + one existing custom resource
ap <<'EOF'
apiVersion: apiextensions.k8s.io/v1
kind: CustomResourceDefinition
metadata: {name: backups.ops.mock.io}
spec:
  group: ops.mock.io
  scope: Namespaced
  names: {plural: backups, singular: backup, kind: Backup, shortNames: [bk]}
  versions:
  - name: v1
    served: true
    storage: true
    schema:
      openAPIV3Schema:
        type: object
        properties:
          spec:
            type: object
            required: [schedule, target]
            properties:
              schedule: {type: string}
              target: {type: string}
              retentionDays: {type: integer}
EOF
kubectl wait --for=condition=Established crd/backups.ops.mock.io --timeout=60s >/dev/null
ap <<'EOF'
apiVersion: ops.mock.io/v1
kind: Backup
metadata: {name: weekly, namespace: mars}
spec: {schedule: "0 3 * * 0", target: "files", retentionDays: 30}
EOF

# Task 28: ServiceAccount bound in the wrong namespace
kubectl -n neptune create sa deployer $DO | ap
kubectl -n default create rolebinding deployer-edit --clusterrole=edit \
  --serviceaccount=neptune:deployer $DO | ap

# Task 29: egress lab
kubectl -n netpol-b run api --image=nginx:1.27-alpine --labels=app=api --port=80 $DO | ap
kubectl -n netpol-b run other --image=nginx:1.27-alpine --labels=app=other --port=80 $DO | ap
kubectl -n netpol-b run restricted --image=busybox:1.36 --labels=app=restricted $DO -- sleep 3600 | ap
kubectl -n netpol-b wait --for=condition=Ready pod/api --timeout=120s >/dev/null
kubectl -n netpol-b expose pod api --name=api-svc --port=80 $DO | ap

echo "Seed complete. Files are in $M"
