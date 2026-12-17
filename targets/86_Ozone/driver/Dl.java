import java.nio.file.Path;
import java.nio.file.Paths;
import java.util.concurrent.TimeUnit;
import org.apache.hadoop.ozone.container.replication.GrpcReplicationClient;

/** Calls the datanode replication download of one container N times (the call another datanode makes on re-replication). */
public class Dl {
  public static void main(String[] a) throws Exception {
    String host = a[0];
    int port = Integer.parseInt(a[1]);
    long containerId = Long.parseLong(a[2]);
    int count = Integer.parseInt(a[3]);
    Path dir = Paths.get(a[4]);
    for (int i = 1; i <= count; i++) {
      GrpcReplicationClient c = new GrpcReplicationClient(host, port, dir);
      Path p = c.download(containerId).get(120, TimeUnit.SECONDS);
      c.shutdown();
      System.out.println("download " + i + " ok " + p + " " + p.toFile().length() + " bytes");
      Thread.sleep(1000);
    }
  }
}
