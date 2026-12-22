// 27_IoTDB leader detection without the leak: the ConfigNode RPC showConfigNodes(), the same call behind the CLI statement `show confignodes`
// (this scenario has no DataNode, so the CLI cannot be used). A ConfigNode answers SUCCESS only if it is the Ratis leader (ConfigManager.showConfigNodes
// -> ConsensusManager.confirmLeader); followers answer REDIRECTION_RECOMMEND. The leader's list shows itself as Leader and the others with their
// heartbeat status: a follower is Running only after a heartbeat from this leader, and the leader starts its heartbeat service after
// ProcedureManager.shiftExecutor(true) (ConfigNodeRegionStateMachine.notifyLeaderChanged), so "another node Running" = leader start-up done.
//
// Usage: java ShowConfigNodes <timeout_s> <exclude_port|-> <min_running_others> <port> [<port>...]
// Polls the given ports (never the excluded one) every 0.5 s until one answers SUCCESS and at least <min_running_others> nodes other than itself and the
// excluded one are Running. Prints "LEADER <internal port>" and the table, exit 0; exit 1 on timeout.
import java.util.ArrayList;
import java.util.List;
import org.apache.iotdb.common.rpc.thrift.TSStatus;
import org.apache.iotdb.confignode.rpc.thrift.IConfigNodeRPCService;
import org.apache.iotdb.confignode.rpc.thrift.TConfigNodeInfo;
import org.apache.iotdb.confignode.rpc.thrift.TShowConfigNodesResp;
import org.apache.iotdb.rpc.RpcTransportFactory;
import org.apache.iotdb.rpc.TConfigurationConst;
import org.apache.thrift.protocol.TBinaryProtocol;
import org.apache.thrift.transport.TSocket;
import org.apache.thrift.transport.TTransport;

public class ShowConfigNodes {
  static TShowConfigNodesResp query(int port) {
    TTransport t = null;
    try {
      t = RpcTransportFactory.INSTANCE.getTransport(new TSocket(TConfigurationConst.defaultTConfiguration, "127.0.0.1", port, 2000));
      t.open();
      return new IConfigNodeRPCService.Client(new TBinaryProtocol(t)).showConfigNodes();
    } catch (Exception e) {
      return null;
    } finally {
      if (t != null) t.close();
    }
  }

  public static void main(String[] a) throws Exception {
    long deadline = System.currentTimeMillis() + Long.parseLong(a[0]) * 1000;
    int exclude = a[1].equals("-") ? -1 : Integer.parseInt(a[1]);
    int minOthers = Integer.parseInt(a[2]);
    List<Integer> ports = new ArrayList<>();
    for (int i = 3; i < a.length; i++) if (Integer.parseInt(a[i]) != exclude) ports.add(Integer.parseInt(a[i]));
    String last = "no answer";
    while (System.currentTimeMillis() < deadline) {
      for (int p : ports) {
        TShowConfigNodesResp r = query(p);
        if (r == null) continue;
        TSStatus s = r.getStatus();
        if (s.getCode() != 200 || !r.isSetConfigNodesInfoList()) { last = "port " + p + " code " + s.getCode(); continue; }
        int running = 0;
        StringBuilder tab = new StringBuilder();
        for (TConfigNodeInfo n : r.getConfigNodesInfoList()) {
          tab.append(n.getConfigNodeId()).append(' ').append(n.getInternalPort()).append(' ').append(n.getStatus()).append(' ').append(n.getRoleType()).append('\n');
          if (n.getInternalPort() != p && n.getInternalPort() != exclude && "Running".equals(n.getStatus())) running++;
        }
        last = "leader " + p + " running others " + running;
        if (running >= minOthers) {
          System.out.print("LEADER " + p + "\n" + tab);
          return;
        }
      }
      Thread.sleep(500);
    }
    System.out.println("TIMEOUT " + last);
    System.exit(1);
  }
}
