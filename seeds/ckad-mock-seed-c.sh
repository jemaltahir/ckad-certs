#!/usr/bin/env bash
# ckad-mock-seed-c.sh: creates everything Mock Exam C (Tasks 31-45) expects.
set -euo pipefail
M=~/ckad-mock-c
DO="--dry-run=client -o yaml"
ap() { kubectl apply -f - >/dev/null; }
mkdir -p $M/image

for ns in c-deploy c-config c-rbac c-quota c-sec c-cron c-canary c-ingress c-netpol c-svc c-legacy; do
  kubectl create ns $ns $DO | ap
done

# Task 31: Deployment to change while paused
kubectl -n c-deploy create deploy ledger --image=nginx:1.25-alpine --replicas=3 $DO | ap

# Task 32: Deployment behind a Service
ap <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata: {name: billing, namespace: c-deploy, labels: {app: billing}}
spec:
  replicas: 2
  selector: {matchLabels: {app: billing}}
  template:
    metadata: {labels: {app: billing}}
    spec:
      containers: [{name: billing, image: "nginx:1.25-alpine", ports: [{containerPort: 80}]}]
---
apiVersion: v1
kind: Service
metadata: {name: billing-svc, namespace: c-deploy}
spec:
  selector: {app: billing}
  ports: [{port: 80, targetPort: 80}]
EOF

# Task 33: Secret + Deployment to mount it
kubectl -n c-config create secret generic db-creds \
  --from-literal=username=orders --from-literal=password='Or4ers!2026' $DO | ap
kubectl -n c-config create deploy orders --image=busybox:1.36 $DO -- sleep 3600 | ap

# Task 34: ConfigMap with one good and one broken key + nginx Deployment
ap <<'EOF'
apiVersion: v1
kind: ConfigMap
metadata: {name: nginx-conf, namespace: c-config}
data:
  default.conf: |
    server {
      listen 8081;
      location / { return 200 "gateway ok\n"; }
    }
  extra.conf: |
    this_directive_does_not_exist on;
EOF
kubectl -n c-config create deploy gateway --image=nginx:1.27-alpine $DO | ap

# Task 35: Deployment that needs a ServiceAccount
kubectl -n c-rbac create deploy inventory --image=busybox:1.36 $DO -- sleep 3600 | ap

# Task 36: quota + Deployment sized to just fit it
ap <<'EOF'
apiVersion: v1
kind: ResourceQuota
metadata: {name: c-quota, namespace: c-quota}
spec:
  hard: {requests.cpu: 500m, limits.cpu: "1", requests.memory: 1Gi, limits.memory: 1Gi}
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: worker, namespace: c-quota}
spec:
  replicas: 3
  selector: {matchLabels: {app: worker}}
  template:
    metadata: {labels: {app: worker}}
    spec:
      containers:
      - name: worker
        image: busybox:1.36
        command: ["sleep", "3600"]
        resources:
          requests: {cpu: 100m, memory: 128Mi}
          limits: {cpu: 200m, memory: 256Mi}
EOF

# Task 37: Deployment to harden
kubectl -n c-sec create deploy reporter --image=busybox:1.36 $DO -- sleep 3600 | ap

# Task 39: image build context
cat > $M/image/Dockerfile <<'EOF'
FROM busybox:1.36
LABEL app=reporter
RUN echo "reporter 2.0" > /version
CMD ["cat", "/version"]
EOF

# Task 40: stable track with 10 replicas + v2 page
ap <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata: {name: checkout-v1, namespace: c-canary}
spec:
  replicas: 10
  selector: {matchLabels: {app: checkout, track: stable}}
  template:
    metadata: {labels: {app: checkout, track: stable}}
    spec:
      containers: [{name: nginx, image: "nginx:1.27-alpine", ports: [{containerPort: 80}]}]
---
apiVersion: v1
kind: Service
metadata: {name: checkout, namespace: c-canary}
spec:
  selector: {app: checkout}
  ports: [{port: 80, targetPort: 80}]
---
apiVersion: v1
kind: ConfigMap
metadata: {name: checkout-v2-html, namespace: c-canary}
data:
  index.html: "checkout v2\n"
EOF

# Tasks 41-42: backends + a broken Ingress
for b in shop-web shop-api catalog; do
  kubectl -n c-ingress create deploy $b --image=hashicorp/http-echo:1.0 $DO \
    -- /http-echo -text=$b -listen=:8080 | ap
done
kubectl -n c-ingress expose deploy shop-web --port=80 --target-port=8080 $DO | ap
kubectl -n c-ingress expose deploy shop-api --port=8080 --target-port=8080 $DO | ap
ap <<'EOF'
apiVersion: v1
kind: Service
metadata: {name: catalog-svc, namespace: c-ingress}
spec:
  selector: {app: catalog-app}
  ports: [{port: 80, targetPort: 8080}]
---
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata: {name: broken-ing, namespace: c-ingress}
spec:
  ingressClassName: nginx
  rules:
  - host: catalog.mock.local
    http:
      paths:
      - path: /catalog/
        pathType: Exact
        backend:
          service: {name: catalog-service, port: {number: 80}}
EOF

# Task 43: locked-down namespace with existing policies
for r in frontend db backend; do
  kubectl -n c-netpol run $r --image=nginx:1.27-alpine --labels=role=$r --port=80 $DO | ap
done
kubectl -n c-netpol run newapp --image=busybox:1.36 --labels=app=newapp $DO -- sleep 3600 | ap
kubectl -n c-netpol wait --for=condition=Ready pod/frontend pod/db pod/backend --timeout=120s >/dev/null
for r in frontend db backend; do
  kubectl -n c-netpol expose pod $r --name=$r-svc --port=80 $DO | ap
done
ap <<'EOF'
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: default-deny, namespace: c-netpol}
spec:
  podSelector: {}
  policyTypes: [Ingress, Egress]
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: allow-dns, namespace: c-netpol}
spec:
  podSelector: {}
  policyTypes: [Egress]
  egress:
  - to:
    - namespaceSelector: {matchLabels: {kubernetes.io/metadata.name: kube-system}}
    ports: [{protocol: UDP, port: 53}, {protocol: TCP, port: 53}]
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: frontend-ingress, namespace: c-netpol}
spec:
  podSelector: {matchLabels: {role: frontend}}
  policyTypes: [Ingress]
  ingress:
  - from: [{podSelector: {matchLabels: {frontend-client: "true"}}}]
    ports: [{protocol: TCP, port: 80}]
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: db-ingress, namespace: c-netpol}
spec:
  podSelector: {matchLabels: {role: db}}
  policyTypes: [Ingress]
  ingress:
  - from: [{podSelector: {matchLabels: {db-client: "true"}}}]
    ports: [{protocol: TCP, port: 80}]
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: frontend-client-egress, namespace: c-netpol}
spec:
  podSelector: {matchLabels: {frontend-client: "true"}}
  policyTypes: [Egress]
  egress:
  - to: [{podSelector: {matchLabels: {role: frontend}}}]
    ports: [{protocol: TCP, port: 80}]
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: db-client-egress, namespace: c-netpol}
spec:
  podSelector: {matchLabels: {db-client: "true"}}
  policyTypes: [Egress]
  egress:
  - to: [{podSelector: {matchLabels: {role: db}}}]
    ports: [{protocol: TCP, port: 80}]
EOF

# Task 44: Service that never gets endpoints
ap <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata: {name: profile, namespace: c-svc}
spec:
  replicas: 2
  selector: {matchLabels: {app: profile}}
  template:
    metadata: {labels: {app: profile}}
    spec:
      containers:
      - name: web
        image: nginx:1.27-alpine
        ports: [{containerPort: 80, name: web}]
        readinessProbe:
          httpGet: {path: /healthz, port: 80}
          periodSeconds: 5
---
apiVersion: v1
kind: Service
metadata: {name: profile-svc, namespace: c-svc}
spec:
  selector: {app: profile}
  ports: [{port: 80, targetPort: http}]
EOF

# Task 45: legacy manifest
cat > $M/legacy-deploy.yaml <<'EOF'
apiVersion: extensions/v1beta1
kind: Deployment
metadata:
  name: legacy-web
  namespace: c-legacy
spec:
  replicas: 2
  template:
    metadata:
      labels:
        app: legacy-web
    spec:
      containers:
      - name: web
        image: nginx:1.27-alpine
        ports:
        - containerPort: 80
EOF

echo "Seed C complete. Files are in $M"
