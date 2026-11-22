#!/usr/bin/env bash
# make-broken.sh: creates 6 files, each with one hidden fault, in ~/ckad-yaml-lab
set -euo pipefail
D=~/ckad-yaml-lab
mkdir -p $D && cd $D

base() {  # a valid Pod; $1 = name
cat <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: $1
spec:
  containers:
  - name: app
    image: busybox:1.36
    command: ["sh", "-c", "echo hello; sleep 3600"]
    volumeMounts:
    - name: data
      mountPath: /data
  volumes:
  - name: data
    emptyDir: {}
EOF
}

# 1: a tab instead of spaces on line 8
base fault-1 | sed '8s/^    /\t/' > fault-1.yaml
# 2: a non-breaking space (copied from a web page or PDF) in the indent of line 11
base fault-2 | sed '11s/^    /   \xc2\xa0/' > fault-2.yaml
# 3: "smart quotes" in the command on line 9 (parses, but the container can't start)
base fault-3 | sed '9s/"/\xe2\x80\x9c/g' > fault-3.yaml
# 4: missing space after the colon on line 8
base fault-4 | sed '8s/image: /image:/' > fault-4.yaml
# 5: volumeMounts indented 2 spaces too little (lands under spec, not the container)
base fault-5 | sed '10,12s/^  //' > fault-5.yaml
# 6: a shell script saved with Windows (CRLF) line endings
printf '#!/usr/bin/env bash\r\nset -euo pipefail\r\n\r\nNS=default\r\necho "Namespace is [$NS]"\r\n' > fault-6.sh

echo "Created in $D:"; ls $D
