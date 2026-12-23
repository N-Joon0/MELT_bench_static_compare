#!/bin/bash
# 20_Flume_2 (FLUME-248), inside the container: trigger.sh I ; one log rotation as in the issue, for every tailed file /work/tail/t*.log (prepare.sh sets up NT of them in one multitail source):
# mv t.log t.log.I, create a new t.log with new content, wait 2 s, delete the rotated file.
# TailSource.Cursor sees the replaced file: resetRAF() drops the old RandomAccessFile, checkForUpdates() opens the new one; the old fd stays open on the deleted file (one fd per file, NT per trigger).
set -u
I=$1
FILES=$(ls /work/tail/t*.log)
for f in $FILES; do
  mv "$f" "$f.$I"
  echo "rotated line $I padding padding padding" > "$f"
done
sleep 2
for f in $FILES; do rm -f "$f.$I"; done
