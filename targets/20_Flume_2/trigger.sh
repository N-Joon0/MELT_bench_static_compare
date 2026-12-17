#!/bin/bash
# 20_Flume_2 (FLUME-248), inside the container: trigger.sh I ; one log rotation as in the issue: mv t.log t.log.I, create a new t.log with new content, wait 2 s, delete the rotated file.
# TailSource.Cursor sees the replaced file: resetRAF() drops the old RandomAccessFile, checkForUpdates() opens the new one; the old fd stays open on the deleted file (one fd per trigger).
set -u
I=$1
mv /work/tail/t.log /work/tail/t.log.$I
echo "rotated line $I padding padding padding" > /work/tail/t.log
sleep 2
rm -f /work/tail/t.log.$I
