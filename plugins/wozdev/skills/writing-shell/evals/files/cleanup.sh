#!/bin/bash
# cleans old build output
DIR=$1
cd $DIR
for f in `ls *.tmp`
do
rm -rf $f
done
echo -e "removed temp files from $DIR"
if [ $2 == "--all" ]; then
  rm -rf $DIR/build/*
fi
