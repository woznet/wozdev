#!/bin/bash
# deploy the site
TARGET=$1
cd $TARGET
git pull
for f in $(ls *.conf); do
  cp $f /etc/nginx/sites-enabled/
done
rm -rf $TARGET/cache/*
echo "deployed to $TARGET"
