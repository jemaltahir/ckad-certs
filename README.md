# ckad-lab (iximiuz branch)

A practice lab for the CKAD (Certified Kubernetes Application Developer) exam that runs in
your browser, on the iximiuz Labs
[Kubernetes Cluster playground](https://labs.iximiuz.com/playgrounds/k8s-omni). The
playground provides a real kubeadm cluster on four VMs; this branch adds what the 82 mock
tasks need on top of it and makes the shell work like the real exam.

The `main` branch does the same on your own Ubuntu machine with minikube. Use this branch
only on the playground: its `ckad-lab.sh` expects the cluster to exist already.

> These are original practice tasks, not real exam questions.

## 1. Start the playground

1. Open the [playground page](https://labs.iximiuz.com/playgrounds/k8s-omni) and sign in.
2. Set **Networking plugin** to **calico** (or cilium). The default, flannel, doesn't
   enforce NetworkPolicy, so Tasks 13, 29, 43 and 59 couldn't be checked with it.
3. Leave **Container runtime** on **containerd**, the runtime the exam uses.
4. Start the playground and open the terminal of the **dev-machine**.

## 2. Set up the lab

On the dev-machine:

```bash
git clone -b ckad-lab-iximiuz https://github.com/jemaltahir/ckad-certs.git ~/ckad-certs
bash ~/ckad-certs/ckad-lab.sh all          # about 3-5 minutes
source ~/.bashrc
bash ~/ckad-certs/ckad-reset.sh A --reseed # seed the exam you want to work on
```

`all` does this, and ends with a self-test that must say `All checks passed.`:

- Installs the tools that are missing on the dev-machine: Helm, podman, yq, jq.
- Makes `local-path` the default StorageClass, for the storage tasks.
- Installs the ingress-nginx controller (IngressClass `nginx`) on ports 80 and 443 of
  `node-01`, and maps the mock hostnames to it in `/etc/hosts`.
- Installs metrics-server, for `kubectl top`.
- Renames the kubeconfig context to `ckad`, which Task 67 expects.
- Sets up the exam-style shell and the `ssh ckad90NN` task hosts.

Clone into `~/ckad-certs`: the task texts and scripts refer to that path. A private
repository can't be cloned from the playground without a token; the repository holds no
secrets, so the simplest fix is to make it public.

**Sessions are temporary.** By default the playground's VMs are destroyed when the session
ends, so a new session means running the four commands again. Copy any answer files you
want to keep before you stop.

**Seed one exam at a time.** The workers have 2 vCPUs and 4 GB each, which is plenty for
one mock exam but tight for all six at once.

## 3. What differs from the task texts

The task texts were written for the minikube lab. On the playground:

| Where a task says | Use here |
| --- | --- |
| node `ckad` | `cplane-01` |
| node `ckad-m02` (Tasks 63, 65) | `node-01` |
| node `ckad-m03` (Task 65) | `node-02` |
| `$(minikube -p ckad ip)` | works unchanged: a small stand-in command returns the IP of `node-01`, which serves the Ingress and every NodePort |
| context `ckad` (Task 67) | works unchanged: the setup renames the context |
| Kubernetes v1.37 | the version the playground ships; the self-test prints it on its first line |
| `ckad-lab.sh preload`, `stop`, `start`, `destroy` | not needed: stop and restart the playground on its page |

The stand-in is a 10-line script at `/usr/local/bin/minikube`. It is not minikube, and it
answers only `minikube ip`.

## Layout

```
~/ckad-certs/
├── README.md
├── ckad-lab.sh              # set up the playground (all, tools, up, sshhosts, hosts, selftest, shell, status)
├── ckad-reset.sh            # wipe one exam's resources; add --reseed to seed it again
├── seeds/
│   ├── ckad-mock-seed.sh    # Exams A and B (Tasks 1-30)
│   ├── ckad-mock-seed-c.sh  # Exam C (Tasks 31-45)
│   ├── ckad-mock-seed-d.sh  # Exam D (Tasks 46-60)
│   ├── ckad-mock-seed-e.sh  # Exam E (Tasks 61-70)
│   └── ckad-mock-seed-f.sh  # Exam F (Tasks 71-82)
├── checks/
│   └── check-a.sh           # auto-scores Mock Exam A: every check, per task and in total
├── yaml-lab/
│   └── make-broken.sh       # 6 files with hidden YAML/script faults, created in ~/ckad-yaml-lab
├── docs/                    # task texts and solutions (see docs/README.md)
└── work/                    # your scratch space for t1.yaml, t2.yaml, ... (not committed)
```

The seed scripts write task input files to `~/ckad-mock`, `~/ckad-mock-c`, `~/ckad-mock-d`,
`~/ckad-mock-e` and `~/ckad-mock-f` on the dev-machine.

## The mock exams

| Exam | Tasks | Focus | Seed and reset |
| --- | --- | --- | --- |
| A | 1-15 | Official curriculum weights | `bash ckad-reset.sh A --reseed` |
| B | 16-30 | Official curriculum weights | (seeded together with A) |
| C | 31-45 | Recent candidates' reports; Deployment-heavy | `bash ckad-reset.sh C --reseed` |
| D | 46-60 | Secrets, RBAC from logs, probes, capabilities, Downward API | `bash ckad-reset.sh D --reseed` |
| E | 61-70 | Labels, hostPath, Helm repos, DaemonSets, contexts, debugging | `bash ckad-reset.sh E --reseed` |
| F | 71-82 | Lifecycle hooks, output formats, images, Helm debugging | `bash ckad-reset.sh F --reseed` |

The task texts are in `docs/`. Only Exam A has an automatic checker; score the others
against each task's check lines.

## Working like the exam

The shell is set up like the real exam's hosts: only the `k` alias and completion.
There is no `$do`, `$now`, `kn` or custom `~/.vimrc`.

Start every task by connecting to its host, and end it with `exit`. The host for task NN
is `ckad90NN`; it is this same machine, with a prompt that shows the host name:

```bash
ssh ckad9013        # Task 13
k -n netpol get po
exit
```

| Instead of | Type |
| --- | --- |
| `$do` | `--dry-run=client -o yaml` |
| `kn mars` | `-n mars` on each command |
| `$now` | `--force --grace-period 0` |
| a custom vimrc | `:set et ts=2 sw=2 sts=2 ai` inside vim |
| `Ctrl+W` | `Ctrl+Alt+W` (in the exam `Ctrl+W` closes the browser tab) |

To get the learning shortcuts back: `bash ckad-lab.sh shell lab`. To return to exam mode:
`bash ckad-lab.sh shell exam`.

## Day to day

| Goal | Command |
| --- | --- |
| Fresh copy of one exam | `bash ckad-reset.sh C --reseed` (A covers Exams A and B) |
| Score Exam A (all tasks / chosen tasks) | `bash checks/check-a.sh` / `bash checks/check-a.sh 4 13` |
| Cluster overview: nodes, networking plugin, Ingress address | `bash ckad-lab.sh status` |
| Run the self-test again | `bash ckad-lab.sh selftest` |
| YAML fault practice | `bash yaml-lab/make-broken.sh`, then work in `~/ckad-yaml-lab` |
| End the session | Stop the playground on its page |

Work on tasks from `~/ckad-certs/work`, so your own YAML files stay in one place.

## Settings

`ckad-lab.sh` reads these environment variables:

| Variable | Default | Meaning |
| --- | --- | --- |
| `INGRESS_NODE` | the first worker (`node-01`) | Node that serves the Ingress on ports 80 and 443 |
| `CONTEXT` | `ckad` | Name the kubeconfig context is renamed to |

## Credits

- The cluster setup starts from Sander van Vugt's minikube setup in
  [sandervanvugt/ckad](https://github.com/sandervanvugt/ckad).
- Task coverage was checked against the official
  [CNCF curriculum](https://github.com/cncf/curriculum) and compared with
  [dgkanatsios/CKAD-exercises](https://github.com/dgkanatsios/CKAD-exercises),
  [tariqm/CKAD-2026](https://github.com/tariqm/CKAD-2026) and
  [sailor-sh/CK-X](https://github.com/sailor-sh/CK-X). All tasks here are written fresh.
- This branch runs on [iximiuz Labs](https://labs.iximiuz.com/) playgrounds.
