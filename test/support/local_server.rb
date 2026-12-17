# These throwaway servers have no TLS. Keep the app's environment out of the fixture.
ENV.delete("PGSSLMODE")
ENV.delete("PGREQUIRESSL")
