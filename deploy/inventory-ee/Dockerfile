FROM quay.io/ansible/awx-ee:24.6.1
USER 0
RUN python3 -m pip install --no-cache-dir bce-python-sdk==0.9.84 volcenginesdk-ecs==5.0.63 && \
    python3 -c 'import baidubce, volcenginesdkecs, yaml'
USER 1000
