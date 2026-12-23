import org.apache.hadoop.conf.Configuration;
import org.apache.hadoop.hbase.*;
import org.apache.hadoop.hbase.client.*;
import org.apache.hadoop.hbase.util.Bytes;
import java.io.*;
import java.nio.file.*;
import java.util.*;

// usage: java Trig94.java prep | trigger <i> [n]
//  prep: pick the 2nd store file of table t1 as victim, save a good copy (/work/victim.good) and its path (/work/victim.path)
//  trigger: disable t1 (closes the region), corrupt the victim file (last 128 bytes zeroed), enable t1 asynchronously (RegionServer runs Store.loadStoreFiles,
//           the corrupt file throws, the master re-assigns at once and every failed attempt leaks the readers again), restore the victim as soon as
//           n (default 1) "Failed open of region" lines have shown up in the
//           server log, wait until the table is available. Prints the number of failed region opens seen during the trigger.
public class Trig94 {
  static long off = 0;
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
      while ((i = s.indexOf("Failed open of region", i)) >= 0) { n++; i += 10; }
    }
    return n;
  }
  public static void main(String[] a) throws Exception {
    Configuration c = HBaseConfiguration.create();
    HBaseAdmin ad = new HBaseAdmin(c);
    File[] logs = new File("/work/logs").listFiles((d, n) -> n.startsWith("hbase--master-") && n.endsWith(".log"));
    File log = logs[0];
    if (a[0].equals("prep")) {
      File dir = new File(new File("/work/hbase-data/t1").listFiles((d, n) -> !n.startsWith(".") && new File(d, n).isDirectory())[0], "f");
      File[] fs = dir.listFiles((d, n) -> !n.startsWith("."));
      Arrays.sort(fs);
      Files.copy(fs[1].toPath(), Paths.get("/work/victim.good"), StandardCopyOption.REPLACE_EXISTING);
      Files.write(Paths.get("/work/victim.path"), fs[1].getAbsolutePath().getBytes());
      System.out.println("victim " + fs[1] + " of " + fs.length);
      return;
    }
    String victim = new String(Files.readAllBytes(Paths.get("/work/victim.path"))).trim();
    off = log.length();
    ad.disableTable("t1");
    try (RandomAccessFile r = new RandomAccessFile(victim, "rw")) {
      r.seek(r.length() - 128); r.write(new byte[128]);
    }
    ad.enableTableAsync(Bytes.toBytes("t1"));
    int failed = 0;
    long t0 = System.currentTimeMillis();
    int want = a.length > 2 ? Integer.parseInt(a[2]) : 1;
    while (failed < want && System.currentTimeMillis() - t0 < 15000L * want) { failed += countNew(log); if (failed < want) Thread.sleep(1); }
    Files.copy(Paths.get("/work/victim.good"), Paths.get(victim), StandardCopyOption.REPLACE_EXISTING);
    t0 = System.currentTimeMillis();
    while (!ad.isTableAvailable(Bytes.toBytes("t1")) && System.currentTimeMillis() - t0 < 30000) { Thread.sleep(100); }
    failed += countNew(log);
    System.out.println("trigger " + a[1] + " failed_opens=" + failed + " available=" + ad.isTableAvailable(Bytes.toBytes("t1")));
  }
}
