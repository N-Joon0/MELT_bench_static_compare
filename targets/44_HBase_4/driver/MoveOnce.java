// 44_HBase_4 trigger client (HBASE-27547), run with the single-file source launcher inside the target container:
//   java -cp "/work/run/conf1:<hbase classpath>" MoveOnce.java
// Moves the only region of table t1 to the other RegionServer (Admin.move): the master first sends the warmup RPC to the destination server, which runs HRegion.warmupHRegion and leaves the
// store file open. Waits until the region is served by the destination. The region alternates between the two RegionServers from trigger to trigger.
import org.apache.hadoop.conf.Configuration;
import org.apache.hadoop.hbase.HBaseConfiguration;
import org.apache.hadoop.hbase.HRegionLocation;
import org.apache.hadoop.hbase.ServerName;
import org.apache.hadoop.hbase.TableName;
import org.apache.hadoop.hbase.client.Admin;
import org.apache.hadoop.hbase.client.Connection;
import org.apache.hadoop.hbase.client.ConnectionFactory;
import org.apache.hadoop.hbase.client.RegionLocator;
import org.apache.hadoop.hbase.util.Bytes;

public class MoveOnce {
  public static void main(String[] a) throws Exception {
    Configuration conf = HBaseConfiguration.create();
    byte[] row = Bytes.toBytes("r");
    try (Connection c = ConnectionFactory.createConnection(conf); Admin admin = c.getAdmin(); RegionLocator rl = c.getRegionLocator(TableName.valueOf("t1"))) {
      HRegionLocation loc = rl.getRegionLocation(row, true);
      ServerName cur = loc.getServerName();
      ServerName dest = null;
      for (ServerName s : admin.getRegionServers()) if (!s.equals(cur)) dest = s;
      if (dest == null) { System.err.println("no second region server"); System.exit(2); }
      admin.move(loc.getRegion().getEncodedNameAsBytes(), dest);
      long deadline = System.currentTimeMillis() + 60000;
      while (System.currentTimeMillis() < deadline) {
        if (rl.getRegionLocation(row, true).getServerName().equals(dest)) { System.out.println("moved to " + dest); return; }
        Thread.sleep(200);
      }
      System.err.println("region did not arrive at " + dest);
      System.exit(1);
    }
  }
}
