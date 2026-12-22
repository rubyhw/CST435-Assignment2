# Word Count Implementation

## 1. Overview

This folder contains the Python baseline (plain Python) and PySpark MapReduce-style implementations for the Word Count algorithm.

- `wordcount_baseline.py`: Sequential implementation using Python's `collections.Counter`.
- **[FOCUS]** `wordcount_spark.py`: Distributed implementation using PySpark's MapReduce approach.

Both implementations use the same tokenisation pattern to ensure consistent word-count results.

## 2. MapReduce Algorithm

The PySpark implementation consists of three main stages:

1. **Map:** Reads text files, extracts individual words using `flatMap()`, and creates key-value pairs in the format `(word, 1)` using `map()`.
2. **Shuffle:** Groups key-value pairs with identical words as keys.
3. **Reduce:** Uses `reduceByKey()` to aggregate the frequencies of identical words.

The implementation uses 32 partitions and caches the resulting word counts for subsequent operations.

## 3. Execution Instructions (How to Run)

**Note:** The following instructions cover the local setup using WSL and Docker on a single PC. Azure deployment and testing are not included.

Run the following commands from the project root directory.

### 3.1 PySpark – Single Worker

Start Spark with one worker:

```bash
docker compose -f docker/docker-compose.yml up -d --scale spark-worker=1
```

Run the Word Count program:

```bash
docker compose -f docker/docker-compose.yml exec -T spark-master \
/opt/spark/bin/spark-submit \
--master spark://spark-master:7077 \
--conf spark.driver.host=spark-master \
/workspace/jobs/wordcount_spark.py \
"/data/<dataset_size>/part-*.txt"
```

### 3.2 PySpark – Multiple Workers

Start Spark with two workers:

```bash
docker compose -f docker/docker-compose.yml up -d --scale spark-worker=2
```

Run the Word Count program using the same `spark-submit` command above.

**Available dataset sizes:** `125mb`, `250mb`, `500mb`, `1gb`.

**Note:** Multiple workers refer to separate Docker worker containers running on the same physical PC, not separate physical machines.

### 3.3 Expected Terminal Output

After running the program, the terminal displays the following information:

```text
===== PySpark Word Count Results =====
Input file: /data/<dataset_size>/part-*.txt
Worker nodes: <worker_count>
Total tokens: <total_tokens>
Distinct words: <distinct_words>

Top 20 words:
<word_1>: <count>
<word_2>: <count>
...
<word_20>: <count>

Execution time: <execution_time> seconds
```

## 4. Python Baseline

The Python baseline can be executed separately for comparison:

```bash
python3 jobs/wordcount_baseline.py data-local/<dataset_size>
```
