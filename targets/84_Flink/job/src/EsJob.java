import java.util.Collections;
import org.apache.flink.api.common.functions.RuntimeContext;
import org.apache.flink.api.common.restartstrategy.RestartStrategies;
import org.apache.flink.streaming.api.environment.StreamExecutionEnvironment;
import org.apache.flink.streaming.connectors.elasticsearch.ElasticsearchSinkFunction;
import org.apache.flink.streaming.connectors.elasticsearch.RequestIndexer;
import org.apache.flink.streaming.connectors.elasticsearch6.ElasticsearchSink;
import org.apache.flink.elasticsearch6.shaded.org.apache.http.HttpHost;
import org.apache.flink.streaming.connectors.elasticsearch6.RestClientFactory;
import org.apache.flink.elasticsearch6.shaded.org.elasticsearch.client.RestClientBuilder;
import org.apache.flink.elasticsearch6.shaded.org.elasticsearch.action.index.IndexRequest;
import org.apache.flink.elasticsearch6.shaded.org.elasticsearch.client.Requests;

/** One Flink job with an Elasticsearch 6 sink pointing at a host where no Elasticsearch listens (the ticket setup: Elasticsearch unreachable while the sink is opened). */
public class EsJob {
  public static void main(String[] args) throws Exception {
    StreamExecutionEnvironment env = StreamExecutionEnvironment.getExecutionEnvironment();
    env.setParallelism(1);
    env.setRestartStrategy(RestartStrategies.noRestart());
    ElasticsearchSink.Builder<String> b = new ElasticsearchSink.Builder<String>(
        Collections.singletonList(new HttpHost("127.0.0.1", 9200, "http")),
        new ElasticsearchSinkFunction<String>() {
          public void process(String element, RuntimeContext ctx, RequestIndexer indexer) {
            indexer.add(Requests.indexRequest().index("t").type("_doc").source("{\"a\":\"" + element + "\"}", org.apache.flink.elasticsearch6.shaded.org.elasticsearch.common.xcontent.XContentType.JSON));
          }
        });
    b.setRestClientFactory(new NoopFactory());
    env.fromElements("x").addSink(b.build());
    env.execute("es-sink-unreachable");
  }
}

/** Replaces the Builder default lambda: the relocation of the fat connector jar breaks $deserializeLambda$ of that lambda (Invalid lambda deserialization). */
class NoopFactory implements RestClientFactory {
  public void configureRestClientBuilder(RestClientBuilder b) { }
}
