import java.io.File;
import java.util.HashSet;
import java.util.Map;
import java.util.Set;
import org.apache.storm.Config;
import org.apache.storm.StormSubmitter;
import org.apache.storm.hdfs.bolt.HdfsBolt;
import org.apache.storm.hdfs.bolt.format.DefaultFileNameFormat;
import org.apache.storm.hdfs.bolt.format.DelimitedRecordFormat;
import org.apache.storm.hdfs.bolt.rotation.FileSizeRotationPolicy;
import org.apache.storm.hdfs.bolt.sync.CountSyncPolicy;
import org.apache.storm.hdfs.common.Partitioner;
import org.apache.storm.spout.SpoutOutputCollector;
import org.apache.storm.task.TopologyContext;
import org.apache.storm.topology.OutputFieldsDeclarer;
import org.apache.storm.topology.TopologyBuilder;
import org.apache.storm.topology.base.BaseRichSpout;
import org.apache.storm.tuple.Fields;
import org.apache.storm.tuple.Tuple;
import org.apache.storm.tuple.Values;
import org.apache.storm.utils.Utils;

// R19-05 STORM-2732: one tuple per file dropped into /work/trig, each with its own partition (= writer key) in HdfsBolt (maxOpenFiles 10)
public class HdfsTopo {
  public static class TrigSpout extends BaseRichSpout {
    private SpoutOutputCollector c;
    private final Set<String> seen = new HashSet<String>();
    public void open(Map conf, TopologyContext ctx, SpoutOutputCollector collector) { c = collector; }
    public void nextTuple() {
      File[] fs = new File("/work/trig").listFiles();
      if (fs != null) {
        for (File f : fs) {
          if (seen.add(f.getName())) { c.emit(new Values(f.getName(), "line-" + f.getName()), f.getName()); }
        }
      }
      Utils.sleep(50);
    }
    public void declareOutputFields(OutputFieldsDeclarer d) { d.declare(new Fields("key", "line")); }
  }
  public static class KeyPartitioner implements Partitioner {
    public String getPartitionPath(Tuple t) { return "/" + t.getStringByField("key"); }
  }
  public static void main(String[] args) throws Exception {
    TopologyBuilder b = new TopologyBuilder();
    b.setSpout("trig", new TrigSpout(), 1);
    HdfsBolt bolt = new HdfsBolt()
        .withFsUrl("hdfs://127.0.0.1:9000")
        .withFileNameFormat(new DefaultFileNameFormat().withPath("/out"))
        .withRecordFormat(new DelimitedRecordFormat().withFieldDelimiter(","))
        .withRotationPolicy(new FileSizeRotationPolicy(1000.0f, FileSizeRotationPolicy.Units.MB))
        .withSyncPolicy(new CountSyncPolicy(1))
        .withPartitioner(new KeyPartitioner())
        .withMaxOpenFiles(10);
    b.setBolt("hdfs", bolt, 1).shuffleGrouping("trig");
    Config conf = new Config();
    conf.setNumWorkers(1);
    conf.setDebug(false);
    StormSubmitter.submitTopology("hdfstopo", conf, b.createTopology());
  }
}
