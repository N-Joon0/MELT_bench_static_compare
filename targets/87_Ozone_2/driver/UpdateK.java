import org.apache.hadoop.hdds.conf.OzoneConfiguration;
import org.apache.hadoop.hdds.protocol.DatanodeDetails;
import org.apache.hadoop.hdds.protocol.datanode.proto.ContainerProtos;
import org.apache.hadoop.hdds.protocol.proto.HddsProtos;
import org.apache.hadoop.hdds.scm.XceiverClientGrpc;
import org.apache.hadoop.hdds.scm.cli.SCMCLI;
import org.apache.hadoop.hdds.scm.client.ScmClient;
import org.apache.hadoop.hdds.scm.pipeline.Pipeline;

/** 87_Ozone_2 trigger client (HDDS-2487): k UpdateContainer requests for one open container over one standalone gRPC connection to its datanode.
 *  Each request runs KeyValueHandler.handleUpdateContainer -> KeyValueContainer.update -> ContainerDataYaml.createContainerFile (the leak line when sync fails).
 *  usage: java UpdateK.java <containerId> <k> */
public class UpdateK {
    public static void main(String[] a) throws Exception {
        long id = Long.parseLong(a[0]);
        int k = Integer.parseInt(a[1]);
        OzoneConfiguration conf = new OzoneConfiguration();
        ScmClient scm = new SCMCLI().createScmClient();
        Pipeline p = scm.getContainerWithPipeline(id).getPipeline();
        Pipeline sp = Pipeline.newBuilder(p).setType(HddsProtos.ReplicationType.STAND_ALONE).build();
        DatanodeDetails dn = sp.getFirstNode();
        XceiverClientGrpc c = new XceiverClientGrpc(sp, conf);
        c.connect();
        int ok = 0, err = 0; String lastErr = "";
        try {
            for (int i = 0; i < k; i++) {
                ContainerProtos.ContainerCommandRequestProto req = ContainerProtos.ContainerCommandRequestProto.newBuilder()
                    .setCmdType(ContainerProtos.Type.UpdateContainer).setContainerID(id).setDatanodeUuid(dn.getUuidString())
                    .setUpdateContainer(ContainerProtos.UpdateContainerRequestProto.newBuilder()
                        .addMetadata(ContainerProtos.KeyValue.newBuilder().setKey("t").setValue(Integer.toString(i))))
                    .build();
                ContainerProtos.ContainerCommandResponseProto r = c.sendCommand(req);
                if (r.getResult() == ContainerProtos.Result.SUCCESS) ok++; else { err++; lastErr = r.getResult() + " " + r.getMessage(); }
            }
        } finally {
            c.close();
            scm.close();
        }
        System.out.println("updates ok=" + ok + " err=" + err + (err > 0 ? " last=" + lastErr : ""));
    }
}
