# Word Count Implementation

## 1. Overview

This folder contains the Python baseline (plain Python) and PySpark MapReduce-style implementations for the Word Count algorithm.

- `wordcount_baseline.py`: Sequential implementation using Python's `collections.Counter`. It does not use Spark.
- **[FOCUS]** `wordcount_spark.py`: Distributed implementation using PySpark's MapReduce approach.

Both implementations use the same tokenisation pattern to ensure consistent word-count results.

## 2. MapReduce Algorithm

The PySpark implementation consists of three main stages:

1. **Map:** Reads the `part-*.txt` files, extracts individual words using `flatMap()`, and creates key-value pairs in the format `(word, 1)` using `map()`.
2. **Shuffle:** Brings key-value pairs with the same word together.
3. **Reduce:** Uses `reduceByKey()` to add up the counts of each word.

The implementation uses 32 partitions and caches the word counts because they are used several times. The timer starts only after all workers are ready, so Spark start-up time is not included.

## 3. Before Running

- Run all commands from the project root directory. On Windows, use WSL (Ubuntu).
- Replace `<dataset_size>` with `125mb`, `250mb`, `500mb` or `1gb`.
- Replace `<worker_count>` with `1` or `2`.

## 4. Run Locally (WSL + Docker)

All containers run on one PC. Docker Desktop must be open, with WSL integration turned on.

### 4.1 Create the dataset (first time only)

```bash
python3 dataset/prepare_data.py --manifest dataset/books_manifest.csv --out data-local
(cd data-local && sha256sum -c SHA256SUMS --quiet && echo "ALL OK")
```

The `data-local/` folder appears as `/data` inside the containers.

### 4.2 Start Spark

```bash
docker compose -f docker/docker-compose.yml up -d --scale spark-worker=<worker_count>
```

### 4.3 Run the PySpark word count

One dataset:

```bash
docker compose -f docker/docker-compose.yml exec -T spark-master \
  /opt/spark/bin/spark-submit \
  --master spark://spark-master:7077 \
  --conf spark.driver.host=spark-master \
  /workspace/jobs/wordcount_spark.py /data/<dataset_size>
```

All datasets:

```bash
for size in 125mb 250mb 500mb 1gb; do
  docker compose -f docker/docker-compose.yml exec -T spark-master \
    /opt/spark/bin/spark-submit \
    --master spark://spark-master:7077 \
    --conf spark.driver.host=spark-master \
    /workspace/jobs/wordcount_spark.py /data/$size </dev/null
done
```

### 4.4 Run the Python baseline

One dataset:

```bash
docker compose -f docker/docker-compose.yml exec -T spark-master \
  python3 /workspace/jobs/wordcount_baseline.py /data/<dataset_size>
```

All datasets:

```bash
for size in 125mb 250mb 500mb 1gb; do
  docker compose -f docker/docker-compose.yml exec -T spark-master \
    python3 /workspace/jobs/wordcount_baseline.py /data/$size </dev/null
done
```

### 4.5 Stop Spark

```bash
docker compose -f docker/docker-compose.yml down
```

## 5. Run on Azure (2 VMs)

The Azure VMs must already be created (see the main `README.md`), and the dataset must be in `/data` on **both** VMs (see `dataset/README.md`).

### 5.1 Start the VMs and Spark

```bash
./azure/vm_power.sh start
./tests/check_network.sh
./cluster/cluster.sh up
```

If the VMs cannot be reached, run `./azure/update_my_ip.sh` and try again.

### 5.2 Set the number of workers

```bash
./cluster/cluster.sh workers <worker_count>
```

`1` runs one worker on `spark-node-2`. `2` runs one worker on each VM.

### 5.3 Run the PySpark word count

One dataset:

```bash
./cluster/cluster.sh submit jobs/wordcount_spark.py /data/<dataset_size>
```

All datasets:

```bash
for size in 125mb 250mb 500mb 1gb; do
  ./cluster/cluster.sh submit jobs/wordcount_spark.py /data/$size </dev/null
done
```

The `submit` command copies the program to `spark-node-1` and runs it there.

### 5.4 Stop the VMs

```bash
./azure/vm_power.sh stop
```

Always stop the VMs after use to save Azure credit.

## 6. Expected Output

```text
===== PySpark Word Count Results =====
Dataset: /data/<dataset_size>
Worker nodes: <worker_count>
Input partitions: 32
Partitions per worker: {'<worker_1>': <partitions>, '<worker_2>': <partitions>}
Total tokens: <total_tokens>
Distinct words: <distinct_words>

Top 20 words:
<word_1>: <count>
<word_2>: <count>
...
<word_20>: <count>

Execution time: <execution_time> seconds
```

- `Partitions per worker` shows how the work was shared. The split can vary between runs.
- For `125mb`, the top 20 should match `dataset/reference_top20_125mb.csv`.
