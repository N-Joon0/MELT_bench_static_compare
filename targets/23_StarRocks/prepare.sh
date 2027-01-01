#!/bin/bash
# 23_StarRocks prepare (runs once after the health check, inside the container, before any trigger): the OAuth2 security integration "oidc" of the survey
# (named in fe.conf authentication_chain = native,oidc by boot.sh). token_server_url / jwks_url = the stand-in IdP that boot.sh starts on 127.0.0.1:9100.
# User alice is not a native user, so her login falls through to the oidc integration (OAuth2). Shipped connect_wait_timeout (oauth2_connect_wait_timeout 300 s).
# Admin client = own raw MySQL-protocol script (driver/sr_admin.py, root without password as shipped); no mysql client in the image.
set -eu
python3 -I /scenario/driver/sr_admin.py --wait 180 \
  "CREATE SECURITY INTEGRATION oidc PROPERTIES (\"type\" = \"authentication_oauth2\", \"auth_server_url\" = \"http://127.0.0.1:9100/authorize\", \"token_server_url\" = \"http://127.0.0.1:9100/token\", \"client_id\" = \"starrocks\", \"client_secret\" = \"secret\", \"redirect_url\" = \"http://127.0.0.1:8030/api/oauth2\", \"jwks_url\" = \"http://127.0.0.1:9100/jwks\", \"principal_field\" = \"sub\")" \
  "SHOW SECURITY INTEGRATIONS"
