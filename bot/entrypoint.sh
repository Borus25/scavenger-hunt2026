#!/bin/bash

gunicorn -w 1 -b 0.0.0.0:8000 webhook:app \
    --worker-class aiohttp.GunicornWebWorker \
    --timeout 300 \
    --preload \
    --log-level debug
#python3 main.py
