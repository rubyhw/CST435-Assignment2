"""Test job: checks that work runs on every worker.

Usage: cluster/cluster.sh submit tests/smoke_job.py [N] [PARTITIONS]
"""
import socket
import sys
from collections import Counter

from pyspark.sql import SparkSession

n = int(sys.argv[1]) if len(sys.argv) > 1 else 2_000_000
parts = int(sys.argv[2]) if len(sys.argv) > 2 else 16
sc = SparkSession.builder.appName("cst435-smoke-test").getOrCreate().sparkContext
nums = sc.range(1, n + 1, numSlices=parts)

# Map/reduce: sum of squares, checked against the closed form n(n+1)(2n+1)/6
total = nums.map(lambda x: x * x).sum()
sum_ok = total == n * (n + 1) * (2 * n + 1) // 6
print(f"sum of squares 1..{n}: {'OK' if sum_ok else 'WRONG'}")

# Shuffle between workers: count numbers by last digit
counts = nums.map(lambda x: (x % 10, 1)).reduceByKey(lambda a, b: a + b).collectAsMap()
shuffle_ok = all(counts[d] == len(range(d or 10, n + 1, 10)) for d in range(10))
print(f"shuffle: {'OK' if shuffle_ok else 'WRONG'}")

# Which machine processed each partition
hosts = nums.mapPartitions(lambda _: [socket.gethostname()]).collect()
print("partitions per machine:", dict(Counter(hosts)))

print("PASS" if sum_ok and shuffle_ok else "FAIL")
sys.exit(0 if sum_ok and shuffle_ok else 1)
