// 38_HBase_2 trigger client (HBase 2.6.0 replication, WALEntryStream reset+open leak), run with the single-file source launcher inside the target container:
//   java -cp "/work/confA:<hbase classpath>" PutOne.java <unique>
// One Put of a small row into table t1 of the source cluster A (replication scope 1): the replication source of A reads the new WAL entry up to EOF of the WAL that is being written, which does
// reset + open of the WAL reader and leaks the old reader (a WAL file fd).
import org.apache.hadoop.conf.Configuration;
import org.apache.hadoop.hbase.HBaseConfiguration;
import org.apache.hadoop.hbase.TableName;
import org.apache.hadoop.hbase.client.Connection;
import org.apache.hadoop.hbase.client.ConnectionFactory;
import org.apache.hadoop.hbase.client.Put;
import org.apache.hadoop.hbase.client.Table;
import org.apache.hadoop.hbase.util.Bytes;

public class PutOne {
  public static void main(String[] a) throws Exception {
    Configuration conf = HBaseConfiguration.create();
    String u = a.length > 0 ? a[0] : Long.toString(System.nanoTime());
    try (Connection c = ConnectionFactory.createConnection(conf); Table t = c.getTable(TableName.valueOf("t1"))) {
      Put p = new Put(Bytes.toBytes("row-" + u));
      p.addColumn(Bytes.toBytes("cf"), Bytes.toBytes("c"), Bytes.toBytes("v" + u));
      t.put(p);
      System.out.println("put row-" + u);
    }
  }
}
