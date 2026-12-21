import org.apache.hadoop.conf.Configuration;
import org.apache.hadoop.hbase.*;
import org.apache.hadoop.hbase.client.*;
import org.apache.hadoop.hbase.util.Bytes;
import java.io.*;
import java.nio.file.*;
import java.util.*;

// usage: java Trig94.java prep <table>... | trigger <i> <table>
//  One table per trigger session (2026-12-21): concurrent triggers on one shared table failed with TableNotEnabledException, so every session
//  slot owns its own table t1..t20 (trigger.sh picks a free slot).
//  prep: for each table, pick the 2nd store file as victim, save a good copy (/work/victim_<table>.good) and its path (/work/victim_<table>.path)
//  trigger: disable the table (closes the region), corrupt the victim file (last 128 bytes zeroed), enable t1 asynchronously (RegionServer runs Store.loadStoreFiles,
//           the corrupt file throws, the master re-assigns at once), restore the victim as soon as the first "Failed open of region" line shows up in the
//           server log, wait until the table is available. Prints the number of failed region opens seen during the trigger.
public class Trig94 {
  static long off = 0;
  static String needle = "Failed open of region";
  static int countNew(File log) throws Exception {
    int n = 0;
    try (RandomAccessFile r = new RandomAccessFile(log, "r")) {
      long len = r.length();
      if (len < off) off = 0;
      r.seek(off);
      byte[] b = new byte[(int) (len - off)];
      r.readFully(b);
      off = len;
      String s = new String(b, "ISO-8859-1");
      int i = 0;
      while ((i = s.indexOf(needle, i)) >= 0) { n++; i += 10; }
    }
    return n;
  }
  static void waitEnabled(HBaseAdmin ad, String table) throws Exception {
    long t0 = System.currentTimeMillis();
    while (!ad.isTableEnabled(table) && System.currentTimeMillis() - t0 < 20000) Thread.sleep(100);
  }
  public static void main(String[] a) throws Exception {
    Configuration c = HBaseConfiguration.create();
    HBaseAdmin ad = new HBaseAdmin(c);
    File[] logs = new File("/work/logs").listFiles((d, n) -> n.startsWith("hbase--master-") && n.endsWith(".log"));
    File log = logs[0];
    if (a[0].equals("prep")) {
      for (int k = 1; k < a.length; k++) {
        String t = a[k];
        File dir = new File(new File("/work/hbase-data/" + t).listFiles((d, n) -> !n.startsWith(".") && new File(d, n).isDirectory())[0], "f");
        File[] fs = dir.listFiles((d, n) -> !n.startsWith("."));
        Arrays.sort(fs);
        if (fs.length < 3) { System.out.println("prep: " + t + " has " + fs.length + " store files"); System.exit(1); }
        Files.copy(fs[1].toPath(), Paths.get("/work/victim_" + t + ".good"), StandardCopyOption.REPLACE_EXISTING);
        Files.write(Paths.get("/work/victim_" + t + ".path"), fs[1].getAbsolutePath().getBytes());
        System.out.println("victim " + fs[1] + " of " + fs.length);
      }
      return;
    }
    String table = a[2];
    // the region name in the log line starts with the table name and a comma: "region=t1," does not match t10..t19
    needle = "Failed open of region=" + table + ",";
    String victim = new String(Files.readAllBytes(Paths.get("/work/victim_" + table + ".path"))).trim();
    off = log.length();
    // isTableAvailable turns true before the master moves the table from ENABLING to ENABLED; under 20 concurrent sessions the next trigger on the
    // same table came too early and disableTable threw TableNotEnabledException: wait for ENABLED here and again at the end
    waitEnabled(ad, table);
    ad.disableTable(table);
    try (RandomAccessFile r = new RandomAccessFile(victim, "rw")) {
      r.seek(r.length() - 128); r.write(new byte[128]);
    }
    ad.enableTableAsync(Bytes.toBytes(table));
    int failed = 0;
    long t0 = System.currentTimeMillis();
    // up to 40 s for the first failed open: with 20 tables cycling, region opens queue behind the RegionServer's 3 open-region handler threads
    while (failed == 0 && System.currentTimeMillis() - t0 < 40000) { failed += countNew(log); if (failed == 0) Thread.sleep(1); }
    Files.copy(Paths.get("/work/victim_" + table + ".good"), Paths.get(victim), StandardCopyOption.REPLACE_EXISTING);
    t0 = System.currentTimeMillis();
    while (!ad.isTableAvailable(Bytes.toBytes(table)) && System.currentTimeMillis() - t0 < 30000) { Thread.sleep(100); }
    failed += countNew(log);
    waitEnabled(ad, table);
    System.out.println("trigger " + a[1] + " table=" + table + " failed_opens=" + failed + " available=" + (ad.isTableAvailable(Bytes.toBytes(table)) && ad.isTableEnabled(table)));
  }
}
