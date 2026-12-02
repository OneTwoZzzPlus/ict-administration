listen {
  port = 4040
  address = "0.0.0.0"
}

namespace "nginx" {
  source {
    files = ["/var/log/nginx/metrics-access.log"]
  }

  format = "$host $remote_addr [$time_local] \"$request\" $status $body_bytes_sent $request_time"

  relabel "host" {
    from = "host"
  }

  histogram_buckets = [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5]
}