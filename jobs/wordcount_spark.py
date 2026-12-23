```python
import json
import re
import socket
import sys
import time
import urllib.request
from collections import Counter
from urllib.parse import urlparse

from pyspark.sql import SparkSession

# Match lowercase words, including words with apostrophes (e.g. don't).
TOKEN_PATTERN = re.compile(r"[a-z]+(?:'[a-z]+)*")

# Number of input and reduce partitions.
NUM_PARTITIONS = 32


def tokenize(line):
    # Convert the line to lowercase and extract all words.
    return TOKEN_PATTERN.findall(line.lower())


def get_num_workers(master_url):
    """Get the number of active workers from the Spark Master."""
    parsed = urlparse(master_url)
    if not parsed.hostname:
        return 0

    # Get the worker information from the Spark Master.
    status_url = f"http://{parsed.hostname}:8080/json/"
    try:
        with urllib.request.urlopen(status_url, timeout=5) as response:
            data = json.loads(response.read().decode("utf-8"))

        # Count workers that are currently alive.
        return sum(
            1 for worker in data.get("workers", [])
            if worker.get("state") == "ALIVE"
        )
    except Exception:
        # Return 0 if the Master cannot be reached.
        return 0


def wait_for_workers(sc, timeout=90):
    """Wait until all active workers have a ready executor."""
    deadline = time.time() + timeout
    while time.time() < deadline:
        workers = get_num_workers(sc.master)

        # Exclude the driver when counting executors.
        executors = sc._jsc.sc().getExecutorMemoryStatus().size() - 1

        if workers > 0 and executors >= workers:
            return workers

        # Check again after one second.
        time.sleep(1)

    print("ERROR: not all workers are ready")
    sys.exit(1)


def main():
    # Check that an input folder was provided.
    if len(sys.argv) != 2:
        print("Usage: wordcount_spark.py <input_folder>")
        sys.exit(1)

    input_folder = sys.argv[1]

    # Create a Spark session and connect to the cluster.
    spark = (
        SparkSession.builder
        .appName("Spark Word Count")
        .getOrCreate()
    )

    sc = spark.sparkContext

    # Wait for the workers before starting the timer.
    num_workers = wait_for_workers(sc)

    # Start measuring the execution time.
    start_time = time.perf_counter()

    # Read the part-*.txt files and split them into partitions.
    lines = sc.textFile(
        input_folder.rstrip("/") + "/part-*.txt",
        minPartitions=NUM_PARTITIONS
    )

    word_counts = (
        lines
        # Split each line into individual words.
        .flatMap(tokenize)
        # Give each word an initial count of 1.
        .map(lambda word: (word, 1))
        # Group the same words and add their counts.
        .reduceByKey(
            lambda a, b: a + b,
            numPartitions=NUM_PARTITIONS
        )
        # Keep the results in memory for the following calculations.
        .cache()
    )

    # Calculate the total number of words and distinct words.
    total_tokens = word_counts.values().sum()
    distinct_words = word_counts.count()

    # Get the 20 most frequent words.
    # Sort by frequency first, then alphabetically for ties.
    top_20 = word_counts.takeOrdered(
        20,
        key=lambda item: (-item[1], item[0])
    )

    # Stop the timer after the word count calculations.
    execution_time = time.perf_counter() - start_time

    # Check which machines processed the input partitions.
    # This check is not included in the execution time.
    hosts = lines.mapPartitions(
        lambda part: [socket.gethostname()]
    ).collect()

    # Display the results.
    print("\n===== PySpark Word Count Results =====")
    print(f"Dataset: {input_folder}")
    print(f"Worker nodes: {num_workers}")
    print(f"Input partitions: {lines.getNumPartitions()}")
    print(f"Partitions per worker: {dict(Counter(hosts))}")
    print(f"Total tokens: {total_tokens}")
    print(f"Distinct words: {distinct_words}")

    # Display the 20 most frequent words.
    print("\nTop 20 words:")
    for word, count in top_20:
        print(f"{word}: {count}")

    # Display the execution time.
    print(f"\nExecution time: {execution_time:.2f} seconds")

    # Release the cached results and stop Spark.
    word_counts.unpersist()
    spark.stop()


if __name__ == "__main__":
    main()
```
