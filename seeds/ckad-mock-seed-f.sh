#!/usr/bin/env bash
# ckad-mock-seed-f.sh: creates everything Mock Exam F (Tasks 71-80) expects.
set -euo pipefail
M=~/ckad-mock-f
DO="--dry-run=client -o yaml"
ap() { kubectl apply -f - >/dev/null; }
mkdir -p $M/goapp $M/inspect $M/charts/out

for ns in f-life f-cols f-storage f-crd f-cpu f-helm; do
  kubectl create ns $ns $DO | ap
done

# Task 72: a mix of Pods to report on
kubectl -n f-cols create deploy alpha --image=nginx:1.27-alpine --replicas=2 $DO | ap
kubectl -n f-cols create deploy beta --image=busybox:1.36 $DO -- sleep 3600 | ap
kubectl -n f-cols run gamma --image=nginx:1.25-alpine --labels=tier=web,env=prod $DO | ap
kubectl -n f-cols run delta --image=busybox:1.36 --labels=tier=batch,env=dev $DO -- sleep 3600 | ap

# Task 75: a Pod that burns a whole CPU
kubectl -n f-cpu run cpu-burner --image=busybox:1.36 $DO -- sh -c 'while true; do :; done' | ap

# Task 76: Go source for a multi-stage build
cat > $M/goapp/main.go <<'EOF'
package main

import "fmt"

func main() {
	fmt.Println("hello from goapp")
}
EOF
printf 'module goapp\n\ngo 1.22\n' > $M/goapp/go.mod

# Task 77: an image to inspect
cat > $M/inspect/Dockerfile <<'EOF'
FROM busybox:1.36
ENV APP_ENV=staging
EXPOSE 8080
USER 1001
CMD ["echo", "inspect-me"]
EOF
if command -v podman >/dev/null; then podman build -q -t localhost/inspect-me:1.0 $M/inspect >/dev/null
elif command -v docker >/dev/null; then docker build -q -t localhost/inspect-me:1.0 $M/inspect >/dev/null
else echo "podman/docker not found: skipping Task 77 image"; fi

# Tasks 79-80: a chart that fails to install, and a chart to package
if command -v helm >/dev/null; then
  rm -rf $M/charts/buggy $M/charts/webapp
  helm create $M/charts/buggy >/dev/null
  sed -i 's/^  port: 80$/  port: "eighty"/' $M/charts/buggy/values.yaml
  helm create $M/charts/webapp >/dev/null
else
  echo "helm not found: skipping Tasks 79-80"
fi

echo "Seed F complete. Files are in $M"
