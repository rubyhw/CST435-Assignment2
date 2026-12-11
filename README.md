# CST435 Assignment 2 – Spark cluster on Docker + Azure

Infrastructure for the group's PySpark MapReduce experiment: a Spark standalone cluster running in
Docker containers on Azure for Students VMs, plus a one-laptop Docker version for local runs.

```
config/cluster.env        all settings (subscription, region, VM size, node count, Spark image, memory)
azure/00_owner_setup.sh   Person 3: resource group + give Person 1 access   (run once)
azure/01_preflight.sh     checks allowed region, VM size and vCPU quota before creating anything
azure/02_create_vms.sh    VNet + firewall + VMs (Docker installed by cloud-init) -> config/nodes.txt
azure/vm_power.sh         start | stop (deallocate, stops billing) | status
azure/refresh_nodes.sh    rebuild config/nodes.txt from Azure
azure/update_my_ip.sh     let SSH in from your current IP (after moving networks)
azure/open_ui_ports.sh    optional: open the Spark web UIs to one IP
azure/destroy.sh          delete everything after submission
cluster/cluster.sh        up N | workers N | status | submit app.py | tunnel | logs | ssh | down
data/sync_data.sh         Person 2: copy datasets to /data on every node and verify they match
tests/check_network.sh    node, Docker and port checks between machines
tests/check_cluster.py    lists workers registered with the master
tests/smoke_job.py        MapReduce test job; shows which executors ran tasks
tests/local_native_test.sh  tests all of the above on one machine without Azure/Docker
docker/docker-compose.yml   one-computer cluster (1 master + N worker containers)
```

## Architecture

```
            your laptop ── SSH (port 22, only from your IP) ──┐
                                                               │
  Azure VNet 10.10.0.0/16, subnet 10.10.1.0/24                 ▼
  ┌──────────────────────────────────┐      ┌──────────────────────────────┐
  │ spark-node-1  10.10.1.11         │      │ spark-node-2  10.10.1.12     │
  │  Docker (host network)           │      │  Docker (host network)       │
  │   cst435-master   :7077 / :8080  │◄────►│   cst435-worker-0  :8081     │
  │   cst435-worker-0 :8081          │      │                              │
  │   driver (spark-submit) :4040    │      │  /data  (same files)         │
  │  /data  (same files)             │      └──────────────────────────────┘
  └──────────────────────────────────┘
```

* **Standalone Spark**: one master (port 7077, web UI 8080) and workers that register with it.
  The driver (`spark-submit`) runs in a throw-away container on the master node.
* **Docker with host networking**: each container uses the VM's own IP, so Spark advertises an
  address the other machines can reach (with Docker's default bridge network it would advertise a
  container-internal 172.17.x.x address that the other VM cannot reach).
* **Firewall**: the NSG allows only SSH from your public IP. Spark ports are only open inside the
  VNet (Azure's default rule). Web UIs are reached through an SSH tunnel.
* **Data**: there is no shared file system (no HDFS), so every node keeps an identical copy of the
  datasets at `/data`. Jobs read `file:///data/...`. Write outputs that must be kept from the
  driver (e.g. `collect()` the small aggregated result) or to `/results` on the master node;
  files written by executors land on whichever worker ran the task.

## Requirements on your laptop
bash, ssh, rsync, curl, python3 and the [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli).
macOS and Linux work as is; on Windows use WSL (Ubuntu).

## 1. One-time Azure setup

```bash
az login
az account list -o table                 # copy the SubscriptionId into config/cluster.env
# Person 3 (subscription owner):
./azure/00_owner_setup.sh person1@student.usm.my
# Person 1:
./azure/01_preflight.sh                  # must say PASSED; if not, change LOCATION / VM_SIZE / NODE_COUNT
./azure/02_create_vms.sh                 # ~5-10 min; creates config/nodes.txt
./tests/check_network.sh                 # ALL CHECKS PASSED
```

Azure for Students limits: you can only deploy to a few allowed regions and the vCPU quota is small
(often only 4 vCPUs). The default (2 × Standard_B2als_v2, 2 vCPU / 4 GiB each) fits in
4 vCPUs. `01_preflight.sh` shows your actual allowed regions and quota.
Teammates who need SSH: put their public keys (one per line) in a file and set `EXTRA_PUBKEYS_FILE`
**before** `02_create_vms.sh`, and give them `config/nodes.txt` and the repo.

## 2. Every working session

```bash
./azure/vm_power.sh start                # VMs + Spark containers come back
./cluster/cluster.sh up                  # master + one worker per node
./cluster/cluster.sh status              # lists ALIVE workers
./cluster/cluster.sh submit tests/smoke_job.py 5000000 16 2     # PASS = job ran on 2 executors
./cluster/cluster.sh tunnel              # in a 2nd terminal: http://localhost:8080 for screenshots
...
./azure/vm_power.sh stop                 # ALWAYS: deallocate so compute billing stops
```
A daily auto-shutdown at 16:00 UTC (midnight Malaysia time) is a safety net, not a substitute.

## 3. Datasets (Person 2)
```bash
./data/sync_data.sh ./datasets           # copies to /data on all nodes, PASS if all fingerprints match
```

## 4. Experiments (Persons 3 and 4)
```bash
./cluster/cluster.sh workers 1           # Spark with 1 worker (placed on spark-node-2)
./cluster/cluster.sh submit jobs/our_job.py /data/small.csv
./cluster/cluster.sh workers 2           # Spark with 2 workers (one per VM)
./cluster/cluster.sh submit jobs/our_job.py /data/small.csv
```
`WORKER_CORES`, `WORKER_MEMORY` and `EXECUTOR_MEMORY` in `config/cluster.env` set each worker's size,
so 1-worker vs 2-worker runs compare like with like. With 1-core workers (`WORKER_CORES=1
WORKER_MEMORY=1g EXECUTOR_MEMORY=700m ./cluster/cluster.sh workers 4`) you can run 1, 2, 3 or 4
workers on the two VMs (keep memory small: each VM has only 4 GiB).

Benchmark notes:
* Time the job inside the script (`time.perf_counter()` around the Spark actions). `submit` also prints
  total wall-clock including container start-up.
* B-series VMs are burstable: they earn CPU credits while idle and are throttled to a base level when
  the credits run out. Repeat each run 3+ times, alternate configurations, and check the
  "CPU Credits Remaining" metric in the portal if timings drift.
* With 2 workers, one worker shares spark-node-1 with the master and the driver. Mention it in the report.
* After `workers N`, killed workers still appear as DEAD in the master UI; only ALIVE ones count.

## 5. Local cluster on one computer (Docker Desktop)
```bash
cd docker
docker compose up -d --scale spark-worker=2
docker compose exec spark-master /opt/spark/bin/spark-submit --master spark://spark-master:7077 \
  --conf spark.driver.host=spark-master /workspace/tests/smoke_job.py 2000000 8 2
docker compose down
```
Datasets go in `data-local/` (mounted at `/data`). On Linux run `chmod 777 results-local` first.

## 6. After submission
```bash
./azure/destroy.sh                       # deletes the resource group (disks and IPs cost credit too)
```

## Troubleshooting
| Symptom | Fix |
|---|---|
| `RequestDisallowedByPolicy` | region not allowed: pick one from `01_preflight.sh` |
| `QuotaExceeded` / `SkuNotAvailable` | fewer nodes, or another size/region (`az vm list-skus -l <region> --size Standard_B2 -o table`) |
| SSH times out | your public IP changed (home vs campus): `./azure/update_my_ip.sh` |
| Fewer workers than expected | `./tests/check_network.sh`, then `./cluster/cluster.sh logs 1 cst435-worker-0` |
| Job fails with "file not found" | the file is missing on some node: `./data/sync_data.sh` |
| `Permission denied` writing output | write under `/results`, not `/data` (read-only in the containers) |
