#!/bin/sh
# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0
exec python3 -m unittest discover -s "$(dirname "$0")" -p 'test_recordings.py'
