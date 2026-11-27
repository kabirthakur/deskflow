#!/bin/bash
# SPDX-FileCopyrightText: 2026 Kabir Thakur
# SPDX-License-Identifier: MIT
HERE="$(cd "$(dirname "$0")" && pwd)"
exec "$HERE/.install.sh" --personal
