# OPTIONAL: only needed if your PySpark job imports packages that are not in the official image
# (e.g. numpy, pandas). Executors run your Python code on every worker, so every node needs the
# same image. Build it on all nodes with:
#     ./cluster/cluster.sh build-image docker/Dockerfile
# then set SPARK_IMAGE="cst435-spark:custom" in config/cluster.env and run ./cluster/cluster.sh up again.
# For the one-laptop cluster: docker build -t cst435-spark:custom docker/ && SPARK_IMAGE=cst435-spark:custom docker compose up -d
ARG BASE=spark:4.1.3-python3
FROM ${BASE}
USER root
# Python 3.10 in the base image (Ubuntu 22.04): pick versions that support it
RUN pip3 install --no-cache-dir numpy==1.26.4 pandas==2.2.3
USER spark
