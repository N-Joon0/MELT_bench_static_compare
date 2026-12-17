#!/bin/bash
# 21_Metacat: one-time Metacat configuration through its own admin web pages (no Metacat code change). Runs inside the container with Tomcat up and Metacat unconfigured.
# Order (survey recipe of R04-36): AuthFile user + auth page, login, global properties (database section), database install, bypass of Solr / Geoserver / DataONE / EZID.
set -eu
W=/work/apache-tomcat-9.0.39/webapps/metacat/WEB-INF
J=/usr/lib/jvm/java-11-openjdk-amd64/bin/java
ADMIN="uid=admin,o=melt,dc=ecoinformatics,dc=org"
PW=admin123
mkdir -p /var/metacat/users /work/tmp
rm -f /var/metacat/users/password.xml /work/tmp/cj.py.txt
cat > /work/tmp/H.java <<EOH
public class H { public static void main(String[] a) { System.out.println(org.mindrot.jbcrypt.BCrypt.hashpw(a[0], org.mindrot.jbcrypt.BCrypt.gensalt())); } }
EOH
HASH="$(cd "$W" && "$J" -cp "lib/*" /work/tmp/H.java "$PW")"
( cd "$W" && "$J" -classpath "lib/*:" edu.ucsb.nceas.metacat.authentication.AuthFile "$W" useradd -h "$HASH" -dn "$ADMIN" ) > /work/tmp/useradd.log 2>&1 || { echo "configure: useradd failed" >&2; tail -3 /work/tmp/useradd.log >&2; exit 1; }
FP="python3 /scenario/driver/formpost.py"
$FP auth "auth.administrators=$ADMIN" > /work/tmp/cfg_auth.out 2>&1
grep -q "Authentication successfully configured" /work/tmp/cfg_auth.out || { echo "configure: auth page failed" >&2; tail -5 /work/tmp/cfg_auth.out >&2; exit 1; }
$FP login "username=$ADMIN" "password=$PW" > /work/tmp/cfg_login.out 2>&1
grep -q "User logged in as" /work/tmp/cfg_login.out || { echo "configure: admin login failed" >&2; tail -5 /work/tmp/cfg_login.out >&2; exit 1; }
$FP properties database.user=metacat database.password=metacat database.type=postgres database.driver=org.postgresql.Driver database.adapter=edu.ucsb.nceas.dbadapter.PostgresqlAdapter > /work/tmp/cfg_props.out 2>&1
grep -q "Properties successfully configured" /work/tmp/cfg_props.out || { echo "configure: properties page failed" >&2; tail -5 /work/tmp/cfg_props.out >&2; exit 1; }
$FP database > /work/tmp/cfg_db.out 2>&1
grep -q "Database successfully" /work/tmp/cfg_db.out || { echo "configure: database page failed" >&2; tail -5 /work/tmp/cfg_db.out >&2; exit 1; }
python3 - <<'EOP'
import re, http.cookiejar, urllib.request
cj = http.cookiejar.MozillaCookieJar("/work/tmp/cj.py.txt"); cj.load(ignore_discard=True)
op = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(cj))
for ct in ("solrserver", "geoserver", "dataone", "ezid"):
    r = op.open("http://localhost:8080/metacat/admin?configureType=%s&bypass=true&processForm=true" % ct).read().decode("utf-8", "replace")
    assert "successfully bypassed" in r, ct
EOP
# GeoTools fails at start-up on JDK 9+: spatial option off (the survey did the same)
sed -i "s/^spatial.runSpatialOption=.*/spatial.runSpatialOption=false/" "$W/metacat.properties"
echo "configure done"
