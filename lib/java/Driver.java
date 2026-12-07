/** Interface of a sidecar_java driver (scenarios/<target>/driver/*.java). One instance lives in one session of one side (BASE or MELT).
 *  init gets the "args" of the trigger spec; send runs ONE leak trigger and returns a short detail text (or throws: the trigger then counts as failed).
 *  A driver may report the wall-clock time (ns since the epoch) at which the leak-causing message left the client by setting arrivalNs inside send (0 = not reported). */
public interface Driver {
    void init(String host, int port, String[] args) throws Exception;
    String send(String unique) throws Exception;
    default long arrivalNs() { return 0L; }
    default void close() { }
}
