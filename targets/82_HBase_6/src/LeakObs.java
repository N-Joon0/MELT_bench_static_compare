import java.io.IOException;
import java.util.Optional;
import org.apache.hadoop.hbase.client.Get;
import org.apache.hadoop.hbase.client.Scan;
import org.apache.hadoop.hbase.coprocessor.ObserverContext;
import org.apache.hadoop.hbase.coprocessor.RegionCoprocessor;
import org.apache.hadoop.hbase.coprocessor.RegionCoprocessorEnvironment;
import org.apache.hadoop.hbase.coprocessor.RegionObserver;
import org.apache.hadoop.hbase.regionserver.InternalScan;
import org.apache.hadoop.hbase.regionserver.RegionScanner;
import org.apache.hadoop.hbase.util.Bytes;

/** Test coprocessor (reporter's setup of HBASE-26533): a Get on row "LEAK" opens an InternalScan with checkOnlyMemStore() on the region. */
public class LeakObs implements RegionCoprocessor, RegionObserver {
  @Override
  public Optional<RegionObserver> getRegionObserver() { return Optional.of(this); }

  @Override
  public void preGetOp(ObserverContext<RegionCoprocessorEnvironment> c, Get get, java.util.List<org.apache.hadoop.hbase.Cell> result) throws IOException {
    if (!Bytes.equals(get.getRow(), Bytes.toBytes("LEAK"))) return;
    InternalScan is = new InternalScan(new Scan());
    is.checkOnlyMemStore();
    try (RegionScanner s = c.getEnvironment().getRegion().getScanner(is)) {
      java.util.List<org.apache.hadoop.hbase.Cell> out = new java.util.ArrayList<>();
      s.next(out);
    }
  }
}
