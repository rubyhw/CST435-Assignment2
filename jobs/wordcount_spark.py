import json
import re
import socket
import sys
import time
import urllib.request
from collections import Counter
from urllib.parse import urlparse

from pyspark.sql import SparkSession

# A word = lowercase letters, with optional apostrophes (e.g. don't).
TOKEN_PATTERN = re.compile(r"[a-z]+(?:'[a-z]+)*")

# Number of input and reduce partitions.
NUM_PARTITIONS = 32


def tokenize(line):
    # Change one line to lowercase and return its words as a list.
    return TOKEN_PATTERN.findall(line.lower())


def get_num_workers(master_url):
    """Ask the Spark Master how many workers are active."""
    parsed = urlparse(master_url)

    if not parsed.hostname:
        return 0

    # The Master shows its status as JSON on port 8080.
    status_url = f"http://{parsed.hostname}:8080/json/"

    try:
        with urllib.request.urlopen(status_url, timeout=5) as response:
            data = json.loads(response.read().decode("utf-8"))

        # Count only the workers that are ALIVE.
        return sum(
            1 for worker in data.get("workers", [])
            if worker.get("state") == "ALIVE"
        )

    except Exception:
        # The Master did not answer, so report 0 workers.
        return 0


def wait_for_workers(sc, timeout=90):
    """Wait until every active worker has a ready executor."""
    deadline = time.time() + timeout

    while time.time() < deadline:
        workers = get_num_workers(sc.master)

        # This list also includes the driver, so subtract 1.
        executors = sc._jsc.sc().getExecutorMemoryStatus().size() - 1

        if workers > 0 and executors >= workers:
            return workers

        # Not ready yet, so check again after 1 second.
        time.sleep(1)

    print("ERROR: not all workers are ready")
    sys.exit(1)


def main():
    # Check that the input folder is provided.
    if len(sys.argv) != 2:
        print("Usage: wordcount_spark.py <input_folder>")
        sys.exit(1)

    input_folder = sys.argv[1]

    # Connect to the Spark cluster.
    spark = (
        SparkSession.builder
        .appName("Spark Word Count")
        .getOrCreate()
    )
    sc = spark.sparkContext

    # Wait for the workers first, so start-up time is not measured.
    num_workers = wait_for_workers(sc)

    # Start measuring the word-count execution time.
    start_time = time.perf_counter()

    # INPUT: read only the part-*.txt files, split into partitions.
    lines = sc.textFile(
        input_folder.rstrip("/") + "/part-*.txt",
        minPartitions=NUM_PARTITIONS
    )

    word_counts = (
        lines
        # MAP: split each line into words.
        .flatMap(tokenize)
        # MAP: turn each word into a (word, 1) pair.
        .map(lambda word: (word, 1))
        # SHUFFLE + REDUCE: bring the same words together and add the 1s.
        .reduceByKey(
            lambda a, b: a + b,
            numPartitions=NUM_PARTITIONS
        )
        # Keep the result in memory because it is used three times below.
        .cache()
    )

    # Spark only starts the work here, when a result is needed.
    total_tokens = word_counts.values().sum()
    distinct_words = word_counts.count()

    # Get the top 20: highest count first, then alphabetical for ties.
    top_20 = word_counts.takeOrdered(
        20,
        key=lambda item: (-item[1], item[0])
    )

    # Stop measuring the word-count execution time.
    execution_time = time.perf_counter() - start_time

    # PROOF OF PARALLEL PROCESSING (not timed):
    # each partition returns the name of the machine that read it.
    hosts = lines.mapPartitions(
        lambda part: [socket.gethostname()]
    ).collect()

    # Display the word-count results.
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

    # Free the memory and disconnect from the cluster.
    word_counts.unpersist()
    spark.stop()


if __name__ == "__main__":
    main()
