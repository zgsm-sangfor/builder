{
  "server": {
    "host": "0.0.0.0",
    "port": "8080",
    "mode": "debug",
    "jwt_secret": "{{PASSWORD_COSTRICT_WEB_JWT_SECRET}}"
  },
  "login_mode": "",
  "database": {
    "type": "sqlite",
    "dsn": "",
    "slow_threshold": 200,
    "ignore_record_not_found_error": false,
    "log": {
      "log_path": "",
      "log_level": "info",
      "console": false,
      "max_size": 10485760,
      "backup": 3
    }
  },
  "nacos": {
    "enabled": false,
    "server_addr": "127.0.0.1",
    "port": 8848,
    "namespace": "public",
    "group": "DEFAULT_GROUP",
    "username": "",
    "password": "",
    "data_id": "costrict-admin-config"
  },
  "casdoor": {
    "enabled": true,
    "service_url": "http://casdoor:39009",
    "client_id": "{{CASDOOR_BUILTIN_CLIENTID}}",
    "client_secret": "{{CASDOOR_BUILTIN_CLIENTSECRET}}",
    "application_id": "app-built-in",
    "organization": "built-in",
    "login_app": "loginApp"
  },
  "higress": {
    "enabled": false,
    "config_path": "/etc/higress",
    "environment": "production"
  },
  "monitor": {
    "enabled": true,
    "check_interval": 60
  },
  "oneapi": {
    "enabled": true,
    "base_url": "http://127.0.0.1:39000",
    "username": "root",
    "password": "r!65Gq7@4acYsB"
  },
  "es": {
    "enabled": true,
    "addresses": "http://es:9200",
    "username": "elastic",
    "password": "{{PASSWORD_ELASTIC}}",
    "index_name": "costrict_metrics_unified_v1",
    "ca_path": "",
    "max_retries": 3
  },
  "user_indicator": {
    "enabled": true,
    "base_url": "http://user-indicator:8080",
    "spec_path": "/internal/indicator/api/v2/metrics/spec",
    "internal_token": "costrict-user-indicator-token"
  },
  "license": {
    "enabled": true,
    "base_url": "http://127.0.0.1:10000",
    "verify": {
      "key_id": "lm-default",
      "max_clock_skew_seconds": 60
    }
  },
  "metrics": {},
  "upgrade": {
    "public_key": "",
    "cloud_url": "",
    "verify_tls": false
  },
  "log": {
    "log_path": "",
    "log_level": "info",
    "console": false,
    "max_size": 10485760,
    "backup": 3
  },
  "daemon": {
    "enabled": false,
    "addr": ""
  },
  "orgd": {
    "enabled": false
  },
  "authz": {
    "enabled": false
  },
  "alert": {
    "ingest_token": ""
  }
}
