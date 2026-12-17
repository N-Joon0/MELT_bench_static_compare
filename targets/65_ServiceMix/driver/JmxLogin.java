import java.util.HashMap;
import java.util.Map;
import javax.management.remote.JMXConnector;
import javax.management.remote.JMXConnectorFactory;
import javax.management.remote.JMXServiceURL;

/** 65_ServiceMix client (SM-2153). Run as `java JmxLogin.java` (single-file launcher) inside the target container: one JMX remote login with smx/smx against the JMX connector of
 *  ServiceMix (conf/jmx.xml, JAAS authenticator, rmi port 1099). The login runs PropertiesLoginModule.login on the server, which opens conf/users-passwords.properties and
 *  conf/groups.properties and never closes them. */
public class JmxLogin {
    public static void main(String[] a) throws Exception {
        JMXServiceURL u = new JMXServiceURL("service:jmx:rmi:///jndi/rmi://localhost:1099/jmxrmi");
        Map<String, Object> env = new HashMap<>();
        env.put(JMXConnector.CREDENTIALS, new String[] {"smx", "smx"});
        JMXConnector c = JMXConnectorFactory.connect(u, env);
        try {
            c.getMBeanServerConnection().getMBeanCount();
        } finally {
            c.close();
        }
        System.out.println("login ok");
    }
}
