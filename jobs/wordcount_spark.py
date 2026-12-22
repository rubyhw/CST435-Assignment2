
import re
import sys
import time
import json
import urllib.request
from urllib.parse import urlparse

from pyspark.sql import SparkSession

# Match words containing lowercase letters and optional apostrophes.
TOKEN_PATTERN = re.compile(r"[a-z]+(?:'[a-z]+)*")

# Number of input and reduce partitions.
NUM_PARTITIONS = 32


def tokenize(line):
    return TOKEN_PATTERN.findall(line.lower())


def get_num_workers(master_url):
    """Get the number of active worker nodes from Spark Master."""
    parsed = urlparse(master_url)

    if not parsed.hostname:
        return 0

    master_url = f"http://{parsed.hostname}:8080/json/"

    try:
        with urllib.request.urlopen(master_url, timeout=5) as response:
            data = json.loads(response.read().decode("utf-8"))

        return sum(
            1 for worker in data.get("workers", [])
            if worker.get("state") == "ALIVE"
        )

    except Exception:
        return 0


def main():
    if len(sys.argv) != 2:
        print("Usage: wordcount_spark.py <input_path>")
        sys.exit(1)

    input_file = sys.argv[1]

    start_time = time.time()

    spark = (
        SparkSession.builder
        .appName("Spark Word Count")
        .getOrCreate()
    )

    sc = spark.sparkContext

    # Get active worker nodes.
    num_workers = get_num_workers(sc.master)

    # Read input and perform word count.
    lines = sc.textFile(
        input_file,
        minPartitions=NUM_PARTITIONS
    )

    word_counts = (
        lines
        .flatMap(tokenize)
        .map(lambda word: (word, 1))
        .reduceByKey(
            lambda a, b: a + b,
            numPartitions=NUM_PARTITIONS
        )
        .cache()
    )

    # Calculate results.
    total_tokens = word_counts.values().sum()
    distinct_words = word_counts.count()

    top_20 = word_counts.takeOrdered(
        20,
        key=lambda item: (-item[1], item[0])
    )

    execution_time = time.time() - start_time

    # Display results.
    print("\n===== PySpark Word Count Results =====")
    print(f"Dataset: {input_file}")
    print(f"Worker nodes: {num_workers}")
    print(f"Total tokens: {total_tokens}")
    print(f"Distinct words: {distinct_words}")

    print("\nTop 20 words:")
    for word, count in top_20:
        print(f"{word}: {count}")

    print(f"\nExecution time: {execution_time:.2f} seconds")

    word_counts.unpersist()
    spark.stop()


if __name__ == "__main__":
    main()
