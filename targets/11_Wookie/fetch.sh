#!/bin/bash
# Runs after sc.py fetch has extracted Wookie. The server DELETES the widgets of build/webapp/wookie/deploy/ when it first boots (it imports them), so the widget the trigger uploads
# (todo.wgt) is kept in /cache/wookie/todo.wgt (copied from the checksummed tarball in the download cache) instead of being read from the server tree.
set -eu
S=/cache/wookie
mkdir -p "$S"
[ -f "$S/todo.wgt" ] || tar -xzf "/cache/11_Wookie__apache-wookie-0.9.1-incubating-standalone.tar.gz" -C "$S" --strip-components=5 --wildcards '*/build/webapp/wookie/deploy/todo.wgt'
test -s "$S/todo.wgt" && echo "fetch.sh done"
