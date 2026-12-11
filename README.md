# CST435 Assignment 2 – Spark cluster on Docker + Azure

A Spark standalone cluster running in Docker containers on two Azure for Students VMs, plus a
one-computer Docker version, for running PySpark MapReduce jobs on a single node and on multiple nodes.
Anyone in the team can build their own copy on their own Azure for Students subscription by following
this README from step 0.

```
config/cluster.env        shared defaults: region, VM size, node count, Spark image, memory
config/local.env.example  copy to config/local.env for YOUR subscription and choices (not committed)
azure/01_preflight.sh     check the allowed region, VM size and vCPU quota before creating anything
azure/02_create_vms.sh    create the resource group, network, firewall and VMs (Docker installed on first boot)
azure/vm_power.sh         start | stop (deallocate, stops billing) | status
azure/update_my_ip.sh     allow SSH from your current IP (after changing networks)
azure/refresh_nodes.sh    rebuild config/nodes.txt from Azure
azure/destroy.sh          delete everything after submission
cluster/cluster.sh        up | workers N | status | submit app.py | logs | ssh | down
tests/check_network.sh    checks the VMs, Docker and the network between them
tests/smoke_job.py        test job: proves work runs on every worker
docker/docker-compose.yml one-computer cluster (1 master + N worker containers)
```

## Architecture

```
            your laptop ── SSH (port 22, only from your IP) ──┐
                                                               │
  Azure VNet 10.10.0.0/16, subnet 10.10.1.0/24                 ▼
  ┌──────────────────────────────────┐      ┌──────────────────────────────┐
  │ spark-node-1  10.10.1.11         │      │ spark-node-2  10.10.1.12     │
  │  Docker (host network)           │      │  Docker (host network)       │
  │   cst435-master    port 7077     │◄────►│   cst435-worker-0            │
  │   cst435-worker-0                │      │                              │
  │   driver (spark-submit)          │      │  /data                       │
  │  /data                           │      └──────────────────────────────┘
  └──────────────────────────────────┘
```

* **Spark standalone**: one master (port 7077) and workers that register with it. The driver
  (`spark-submit`) runs in a short-lived container on spark-node-1.
* **Docker host networking**: each container uses its VM's own IP, so Spark advertises addresses the
  other VM can reach.
* **Firewall**: only SSH from your public IP is allowed in. Spark's ports are open only inside the VNet.
* **Storage**: no HDFS. Every VM has a `/data` folder (read-only in the containers) that must hold the
  same dataset files, and a writable `/results` folder.

## 0. Install the tools (once)
macOS (Homebrew):
```bash
brew install azure-cli
brew install --cask docker        # Docker Desktop; open it once
```
Windows: use WSL (Ubuntu) and run `curl -sL https://aka.ms/InstallAzureCLIDeb | sudo bash` inside it,
plus Docker Desktop with WSL integration.

## 1. Create the cluster (once)
First sign up for **Azure for Students** at https://azure.microsoft.com/free/students with your
university email (free, no credit card). Without it, `az login` reports "No subscriptions found".
```bash
az login                                    # sign in with your university account
az account list -o table                    # copy the SubscriptionId of YOUR Azure for Students row
cp config/local.env.example config/local.env    # then put the SubscriptionId in config/local.env
./azure/01_preflight.sh                     # must end in PASSED
./azure/02_create_vms.sh                    # 5-10 min, safe to re-run
./tests/check_network.sh                    # ALL CHECKS PASSED
```
Each student subscription allows only a few regions, VM sizes and vCPUs, and they differ per person.
The default region is `malaysiawest`, because Southeast Asia was not allowed on our USM
subscriptions. If preflight fails, put what it suggests in `config/local.env` (e.g. `LOCATION="eastasia"`
or a different `VM_SIZE`) and run it again. Every script prints which account and subscription it
is using; check it's yours.

## 2. Every session
```bash
./azure/vm_power.sh start                   # Spark containers restart by themselves
./azure/update_my_ip.sh                     # if you're on a different network than last time
./cluster/cluster.sh up                     # master + one worker per VM
./cluster/cluster.sh status                 # 2 ALIVE workers
./cluster/cluster.sh submit tests/smoke_job.py 5000000 16 2      # must print PASS
./azure/vm_power.sh stop                    # ALWAYS: deallocate so billing stops
```

## 3. Single node vs multiple nodes
```bash
./cluster/cluster.sh workers 1              # 1 worker (on spark-node-2)
./cluster/cluster.sh workers 2              # 2 workers (one per VM)
./cluster/cluster.sh submit your_job.py args
```
Worker size is set by `WORKER_CORES`, `WORKER_MEMORY` and `EXECUTOR_MEMORY` in `config/cluster.env`.

## 4. One computer with Docker Desktop
```bash
cd docker
docker compose up -d --scale spark-worker=2
docker compose exec spark-master /opt/spark/bin/spark-submit --master spark://spark-master:7077 \
  --conf spark.driver.host=spark-master /workspace/tests/smoke_job.py 2000000 8 2
docker compose down
```
Datasets go in `data-local/` (mounted at `/data`).

## 5. After submission
```bash
./azure/destroy.sh                          # deletes the VMs, disks and IPs
```

## Troubleshooting
| Symptom | Fix |
|---|---|
| `RequestDisallowedByAzure` | region not allowed: use one that `01_preflight.sh` lists |
| SSH times out | your IP changed: `./azure/update_my_ip.sh` |
| Fewer workers than expected | `./tests/check_network.sh`, then `./cluster/cluster.sh logs 1 cst435-worker-0` |
| `Permission denied` reading a file | Spark runs as user `spark` in the containers; `submit` makes job files and `/data` readable |
| "file not found" in a job | the file is missing from `/data` on one of the VMs: every VM needs the same files |
