# ckad-lab

A practice lab for the CKAD (Certified Kubernetes Application Developer) exam: a 3-node
Kubernetes cluster on one Ubuntu machine, set up to work like the real exam, plus seed
scripts for 82 original mock tasks in six mock exams.

- **Like the exam:** Kubernetes v1.37, only the `k` alias and completion, and every task
  solved on a host you reach with `ssh`.
- **One command** on a fresh Ubuntu machine installs everything and builds the cluster.
- **Realistic tasks:** most start from something already broken or half-built, which the
  seed scripts create for you.

> These are original practice tasks, not real exam questions.

## Quick start

On a fresh Ubuntu machine (8 vCPUs and 48 GB RAM or more), as a normal user with sudo rights:

```bash
sudo apt-get update && sudo apt-get install -y git
git clone https://github.com/<your-username>/ckad-lab.git ~/ckad-certs
bash ~/ckad-certs/ckad-lab.sh all          # 10-15 minutes; asks for your sudo password
```

`all` installs Docker, kubectl, minikube, Helm, podman, yq and an SSH server, builds the
cluster (falling back to the latest stable Kubernetes if minikube can't start v1.37.0),
sets up the exam hosts and `/etc/hosts`, and runs a self-test that must end with
`All checks passed.` Then open a new terminal and seed the exams:

```bash
bash ~/ckad-certs/ckad-reset.sh all --reseed
```

Clone into `~/ckad-certs`: the task texts and scripts refer to that path.

## Layout

```
~/ckad-certs/
├── README.md
├── ckad-lab.sh              # build and manage the cluster (all, install, up, selftest, hosts, sshhosts, shell, preload, stop, start, destroy)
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
`~/ckad-mock-e` and `~/ckad-mock-f`, outside the repository, because the task texts refer
to those exact paths.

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
| Score Exam A (all tasks / chosen tasks) | `bash checks/check-a.sh` / `bash checks/check-a.sh 4 13` |
| Fresh copy of one exam | `bash ckad-reset.sh C --reseed` (A covers Exams A and B) |
| Reset without reseeding | `bash ckad-reset.sh D` |
| Fresh copy of everything | `bash ckad-reset.sh all --reseed` |
| YAML fault practice | `bash yaml-lab/make-broken.sh`, then work in `~/ckad-yaml-lab` |
| Pause / resume the cluster | `bash ckad-lab.sh stop` / `bash ckad-lab.sh start` |
| Rebuild the cluster | `bash ckad-lab.sh destroy && bash ckad-lab.sh up` |

Work on tasks from `~/ckad-certs/work`, so your own YAML files stay in one place:
`cd ~/ckad-certs/work && rm -f t*.yaml` gives you a clean start.

## Settings

`ckad-lab.sh` reads these environment variables:

| Variable | Default | Meaning |
| --- | --- | --- |
| `K8S_VERSION` | `v1.37.0` | The exam's version. Use `K8S_VERSION=stable` for the latest release |
| `NODE_CPUS` | `2` | vCPUs per node (3 nodes on an 8 vCPU machine) |
| `NODE_MEM` | `12g` | Memory per node |
| `TAINT_CP` | `1` | Keep workloads off the control plane, as in the exam |

## Credits

- The cluster setup starts from Sander van Vugt's minikube setup in
  [sandervanvugt/ckad](https://github.com/sandervanvugt/ckad).
- Task coverage was checked against the official
  [CNCF curriculum](https://github.com/cncf/curriculum) and compared with
  [dgkanatsios/CKAD-exercises](https://github.com/dgkanatsios/CKAD-exercises),
  [tariqm/CKAD-2026](https://github.com/tariqm/CKAD-2026) and
  [sailor-sh/CK-X](https://github.com/sailor-sh/CK-X). All tasks here are written fresh.
