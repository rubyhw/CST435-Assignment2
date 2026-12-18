# CST435 A2 – Spark cluster (Docker + Azure)

Spark standalone in Docker on 2 Azure VMs, for our single-node vs multi-node runs. There's also a
laptop-only version (Docker Compose) for testing jobs.

Everyone uses their **own** Azure for Students subscription. No need to share logins or keys.

## Files
```
config/cluster.env         shared defaults (region, VM size, memory)
config/local.env.example   copy to config/local.env, put your subscription in it (not committed)
azure/01_preflight.sh      checks region / VM size / quota before creating anything
azure/02_create_vms.sh     creates everything: VMs, network, firewall, Docker
azure/vm_power.sh          start | stop | status
azure/update_my_ip.sh      run if SSH times out after you change wifi
azure/destroy.sh           delete everything (after submission)
cluster/cluster.sh         up | workers N | status | submit job.py | logs | ssh | down
tests/check_network.sh     checks the VMs can talk to each other
tests/smoke_job.py         test job, should print PASS
docker/docker-compose.yml  laptop-only cluster
```

## Setup (once, ~20 min)
1. Install the Azure CLI and Docker Desktop (open Docker once after installing):
   ```bash
   brew install azure-cli
   brew install --cask docker
   ```
   On Windows: use WSL (Ubuntu), run `curl -sL https://aka.ms/InstallAzureCLIDeb | sudo bash` in it, and
   install Docker Desktop with WSL integration.
2. Activate Azure for Students with your USM email: https://azure.microsoft.com/free/students
   (free, no card). I skipped this at first and `az login` just said "No subscriptions found".
3. Sign in and save your subscription:
   ```bash
   az login
   az account list -o table                        # copy your SubscriptionId
   cp config/local.env.example config/local.env    # paste it into config/local.env
   ```
4. Create the cluster:
   ```bash
   ./azure/01_preflight.sh       # must end in PASSED
   ./azure/02_create_vms.sh      # 5-10 min, safe to re-run
   ./tests/check_network.sh      # ALL CHECKS PASSED
   ```
   Default region is `malaysiawest`. If preflight fails, put the region or size it suggests into
   `config/local.env` and rerun.

## Each session
```bash
./azure/vm_power.sh start
./cluster/cluster.sh up
./cluster/cluster.sh status                                   # 2 ALIVE workers
./cluster/cluster.sh submit tests/smoke_job.py 5000000 16 2   # PASS
./azure/vm_power.sh stop                                      # ALWAYS
```
There's no auto-shutdown in `malaysiawest`, so if you forget `stop`, the VMs keep eating credit.

## Single node vs multi node
```bash
./cluster/cluster.sh workers 1        # 1 worker, on spark-node-2
./cluster/cluster.sh workers 2        # 2 workers, one per VM
./cluster/cluster.sh submit your_job.py args
```
Worker size is in `config/cluster.env` (`WORKER_CORES`, `WORKER_MEMORY`, `EXECUTOR_MEMORY`).

## How it's set up
```
            laptop ── SSH (port 22, your IP only) ──┐
                                                     │
  Azure VNet 10.10.0.0/16                            ▼
  ┌──────────────────────────────┐      ┌──────────────────────────────┐
  │ spark-node-1  10.10.1.11     │      │ spark-node-2  10.10.1.12     │
  │  Docker (host network)       │      │  Docker (host network)       │
  │   master (port 7077)         │◄────►│   worker                     │
  │   worker                     │      │                              │
  │   driver (spark-submit)      │      │  /data                       │
  │  /data                       │      └──────────────────────────────┘
  └──────────────────────────────┘
```
- Containers use host networking, so Spark uses the VM's own IP and the other VM can reach it.
- Only SSH from your IP gets in. Spark ports are open inside the VNet only.
- No HDFS: each VM has its own `/data` (read-only for Spark), so both VMs need the same dataset files at
  the same path. `/results` is writable.

## Laptop only (Docker Desktop)
```bash
cd docker
docker compose up -d --scale spark-worker=2
docker compose exec spark-master /opt/spark/bin/spark-submit --master spark://spark-master:7077 \
  --conf spark.driver.host=spark-master /workspace/tests/smoke_job.py 2000000 8 2
docker compose down
```
Put datasets in `data-local/` (shows up as `/data`).

## After submission
```bash
./azure/destroy.sh      # deletes the VMs, disks and IPs
```

