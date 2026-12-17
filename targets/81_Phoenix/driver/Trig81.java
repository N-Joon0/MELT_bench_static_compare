import java.io.RandomAccessFile;
import java.nio.channels.FileChannel;
import java.nio.channels.FileLock;
import java.nio.file.*;
import java.sql.*;
import java.util.*;
import org.apache.hadoop.conf.Configuration;
import org.apache.hadoop.hbase.HBaseConfiguration;
import org.apache.hadoop.hbase.TableName;
import org.apache.hadoop.hbase.client.*;

/**
 * 81_Phoenix driver (PHOENIX-5126). Run with the Phoenix 4.14.1 client jar (it contains the HBase 1.4 client) and /work/conf on the class path.
 *   prep     create t2 + global index i2, upsert row 1 (100000 byte column big, small indexed column v: v lands in the 2nd data block), flush
 *   trigger  one leak cycle (serialised by /work/trig.lock): zero the first 16 bytes of the 2nd data block of the live T2 store file, indexed upsert of row 1
 *            (Indexer -> LocalTable.getCurrentRowState: region.getScanner ok, scanner.next throws IOException, 4.14.1 does not close the scanner), restore the 16 bytes,
 *            upsert one more row, flush T2, major compact T2 (the replaced store file stays referenced by the leaked scanner).
 */
public class Trig81 {
  static Path storeFile() throws Exception {
    List<Path> l = new ArrayList<>();
    try (DirectoryStream<Path> rs = Files.newDirectoryStream(Paths.get("/work/hbase-data/data/default/T2"))) {
      for (Path r : rs) {
        Path cf = r.resolve("0");
        if (!Files.isDirectory(cf)) continue;
        try (DirectoryStream<Path> fs = Files.newDirectoryStream(cf)) { for (Path f : fs) if (!f.getFileName().toString().endsWith(".tmp") && f.toFile().length() > 50000) l.add(f); }
      }
    }
    l.sort(Comparator.comparingLong((Path p) -> p.toFile().lastModified()).reversed());
    if (l.isEmpty()) throw new RuntimeException("no store file");
    return l.get(0);
  }
  static long secondBlock(Path f) throws Exception {
    byte[] d = Files.readAllBytes(f);
    byte[] m = "DATABLK".getBytes("US-ASCII");
    int a = idx(d, m, 0), b = idx(d, m, a + 1);
    return b;
  }
  static int idx(byte[] d, byte[] m, int from) {
    if (from < 0) return -1;
    outer: for (int i = from; i <= d.length - m.length; i++) { for (int j = 0; j < m.length; j++) if (d[i + j] != m[j]) continue outer; return i; }
    return -1;
  }
  static void flushMajor(Admin ad, TableName t, boolean wait) throws Exception {
    ad.flush(t);
    if (!wait) return;
    ad.majorCompact(t);
    for (int s = 0; s < 90; s++) { if (String.valueOf(ad.getCompactionState(t)).equals("NONE")) return; Thread.sleep(1000); }
  }
  public static void main(String[] a) throws Exception {
    Class.forName("org.apache.phoenix.jdbc.PhoenixDriver");
    Configuration c = HBaseConfiguration.create();
    String mode = a[0];
    try (java.sql.Connection cn = DriverManager.getConnection("jdbc:phoenix:localhost:2181"); org.apache.hadoop.hbase.client.Connection hb = ConnectionFactory.createConnection(c); Admin ad = hb.getAdmin()) {
      cn.setAutoCommit(false);
      TableName t = TableName.valueOf("T2");
      if (mode.equals("prep")) {
        try (Statement s = cn.createStatement()) {
          s.execute("create table if not exists t2 (id integer primary key, big varchar, v varchar)");
          s.execute("create index if not exists i2 on t2 (v)");
        }
        StringBuilder big = new StringBuilder(); for (int i = 0; i < 100000; i++) big.append('x');
        try (PreparedStatement p = cn.prepareStatement("upsert into t2 values (1, ?, 'a')")) { p.setString(1, big.toString()); p.execute(); }
        cn.commit();
        flushMajor(ad, t, false);
        Thread.sleep(2000);
        Path f = storeFile();
        System.out.println("prep ok store file " + f + " second block at " + secondBlock(f));
        return;
      }
      String u = a.length > 1 ? a[1] : String.valueOf(System.nanoTime());
      long id = 2 + (Math.abs((long) u.hashCode() + System.nanoTime()) % 1000000000L);
      try (FileChannel lc = FileChannel.open(Paths.get("/work/trig.lock"), StandardOpenOption.CREATE, StandardOpenOption.WRITE); FileLock lock = lc.lock()) {
        // 1 healthy upsert of a new row and a flush: the store now has the big file F and a small file N, so the compaction below replaces F
        try (PreparedStatement p = cn.prepareStatement("upsert into t2 values (?, 's', ?)")) { p.setLong(1, id); p.setString(2, "y" + u); p.execute(); cn.commit(); }
        ad.flush(t);
        Thread.sleep(500);
        // 2 corrupt the 2nd data block header of F, indexed upsert of row 1 (fails in scanner.next = the leak), restore.
        //   (The failed read leaves the corrupt header in the per-thread prefetched-header cache of F's reader: F must not be read again, so the compaction comes next.)
        Path f = storeFile();
        long off = secondBlock(f);
        if (off <= 0) throw new RuntimeException("no second block in " + f);
        byte[] saved = new byte[16];
        String err = "none";
        try (RandomAccessFile r = new RandomAccessFile(f.toFile(), "rw")) {
          r.seek(off); r.readFully(saved);
          r.seek(off); r.write(new byte[16]);
          try (PreparedStatement p = cn.prepareStatement("upsert into t2 (id, v) values (1, ?)")) { p.setString(1, "z" + u); p.execute(); cn.commit(); }
          catch (SQLException e) { err = e.getClass().getSimpleName(); try { cn.rollback(); } catch (SQLException ignore) {} }
          finally { r.seek(off); r.write(saved); }
        }
        // 3 major compaction: F + N -> G (a fresh reader); F stays open behind the leaked scanner
        flushMajor(ad, t, true);
        System.out.println("trigger done id=" + id + " first_upsert_exception=" + err + " file=" + f.getFileName());
        if (err.equals("none")) System.exit(3);
      }
    }
  }
}
