"""Cluster smoke test: proves that a PySpark MapReduce job really runs across the workers.

    ./cluster/cluster.sh submit tests/smoke_job.py [N] [PARTITIONS] [EXPECTED_EXECUTORS]

1. Map/reduce over the numbers 1..N (sum of squares) and checks the answer against n(n+1)(2n+1)/6.
2. Word count (flatMap -> map -> reduceByKey) on a generated text and checks the counts.
3. Asks the driver's REST API which executors ran how many tasks, so you can see that every
   worker took part. Prints PASS/FAIL and exits non-zero on failure.
"""
import json
import socket
import sys
import time
import urllib.request
from collections import Counter

from pyspark import TaskContext
from pyspark.sql import SparkSession

n = int(sys.argv[1]) if len(sys.argv) > 1 else 2_000_000
expected_execs = int(sys.argv[3]) if len(sys.argv) > 3 else 0

spark = SparkSession.builder.appName("cst435-smoke-test").getOrCreate()
sc = spark.sparkContext
sc.setLogLevel("WARN")
parts = int(sys.argv[2]) if len(sys.argv) > 2 else max(8, sc.defaultParallelism * 2)
ok = True

# 1) map -> reduce over numbers
t0 = time.time()


def partition_summary(it):
    s = c = 0
    for x in it:
        s += x * x
        c += 1
    yield (socket.gethostname(), TaskContext.get().partitionId(), c, s)


rows = sc.range(1, n + 1, numSlices=parts).mapPartitions(partition_summary).collect()
total = sum(r[3] for r in rows)
expected = n * (n + 1) * (2 * n + 1) // 6
t_sum = time.time() - t0
print(f"[1] sum of squares 1..{n:,} over {parts} partitions: {'OK' if total == expected else 'WRONG'} "
      f"({t_sum:.2f} s)")
ok &= total == expected
by_host = Counter(r[0] for r in rows)
print("    partitions processed per machine:", dict(by_host))

# 2) word count, the classic MapReduce example
t0 = time.time()
line = "the quick brown fox jumps over the lazy dog"
reps = 20_000
counts = (sc.parallelize([line] * reps, parts)
          .flatMap(str.split)
          .map(lambda w: (w, 1))
          .reduceByKey(lambda a, b: a + b)
          .collectAsMap())
wc_ok = counts.get("the") == 2 * reps and counts.get("fox") == reps and len(counts) == 8
print(f"[2] word count: {'OK' if wc_ok else 'WRONG'} ({time.time() - t0:.2f} s) -> {dict(sorted(counts.items()))}")
ok &= wc_ok

# 3) which executors did the work (driver REST API, port 4040)
try:
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    url = f"{sc.uiWebUrl}/api/v1/applications/{sc.applicationId}/executors"
    execs = [e for e in json.load(opener.open(url, timeout=10)) if e["id"] != "driver"]
    print(f"[3] executors ({len(execs)}):")
    for e in sorted(execs, key=lambda e: e["hostPort"]):
        print(f"    executor {e['id']:>3}  {e['hostPort']:<22} cores={e['totalCores']}  tasks done={e['completedTasks']}")
    idle = [e for e in execs if e["completedTasks"] == 0]
    if idle:
        print(f"    WARNING: {len(idle)} executor(s) ran no tasks (use more partitions)")
    if expected_execs and len(execs) < expected_execs:
        print(f"    expected at least {expected_execs} executors")
        ok = False
except Exception as exc:  # the REST check is informative; don't fail the test on it alone
    print(f"[3] could not read executor list: {exc}")

print("PASS" if ok else "FAIL")
spark.stop()
sys.exit(0 if ok else 1)
