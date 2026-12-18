# CST435 Assignment 2: Spark cluster on Docker and Azure

Spark standalone cluster running in Docker on two Azure VMs, used for the single-node and multi-node
runs. `docker/docker-compose.yml` runs the same cluster on one computer for testing jobs.

Each team member uses their own Azure for Students subscription.

## Files
```
config/cluster.env         default settings (region, VM size, Spark memory)
config/local.env.example   template for config/local.env (subscription ID, not committed)
azure/01_preflight.sh      checks region, VM size and vCPU quota
azure/02_create_vms.sh     creates the network, firewall and VMs
azure/vm_power.sh          start | stop | status
azure/update_my_ip.sh      allows SSH from your current IP
azure/destroy.sh           deletes all Azure resources
cluster/cluster.sh         up | workers N | status | submit | logs | ssh | down
tests/check_network.sh     checks the VMs and the network between them
tests/smoke_job.py         test job
docker/docker-compose.yml  cluster on one computer
```

## Setup
1. Install the Azure CLI and Docker Desktop. Open Docker Desktop once after installing it.
   ```bash
   brew install azure-cli
   brew install --cask docker
   ```
   On Windows, use WSL (Ubuntu): install the Azure CLI with
   `curl -sL https://aka.ms/InstallAzureCLIDeb | sudo bash` and enable WSL integration in Docker Desktop.
2. Activate Azure for Students with your USM email at https://azure.microsoft.com/free/students.
3. Sign in and set your subscription ID in `config/local.env`:
   ```bash
   az login
   az account list -o table
   cp config/local.env.example config/local.env
   ```
4. Create the cluster:
   ```bash
   ./azure/01_preflight.sh
   ./azure/02_create_vms.sh
   ./tests/check_network.sh
   ```
   The default region is `malaysiawest`. If the preflight check fails, set `LOCATION` or `VM_SIZE` in
   `config/local.env` and run it again.

## Running a session
```bash
./azure/vm_power.sh start
./cluster/cluster.sh up
./cluster/cluster.sh status
./cluster/cluster.sh submit tests/smoke_job.py 5000000 16
./azure/vm_power.sh stop
```
`malaysiawest` does not support auto-shutdown. Stop the VMs after every session.

## Single node and multi node
```bash
./cluster/cluster.sh workers 1
./cluster/cluster.sh workers 2
./cluster/cluster.sh submit job.py [args]
```
`workers 1` runs one worker on spark-node-2. `workers 2` runs one worker on each VM. Worker resources are set in `config/cluster.env` (`WORKER_CORES`, `WORKER_MEMORY`, `EXECUTOR_MEMORY`).

## Architecture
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
- Containers use host networking, so Spark advertises each VM's private IP.
- The firewall allows SSH from your IP only. Spark ports are reachable inside the VNet only.
- There is no shared file system. Each VM reads input from its own `/data` (read-only), so the same
  dataset files must be on both VMs at the same path. Output goes to `/results`.

## Cluster on one computer
```bash
cd docker
docker compose up -d --scale spark-worker=2
docker compose exec spark-master /opt/spark/bin/spark-submit --master spark://spark-master:7077 \
  --conf spark.driver.host=spark-master /workspace/tests/smoke_job.py 2000000 8
docker compose down
```
Files in `data-local/` appear as `/data` in the containers.

## After submission
```bash
./azure/destroy.sh
```
