#!/bin/bash
# =============================================================================
# The environment an agent's processes need to go through the MITM proxy.
#
# One list, two users: start-mitm.sh exports it in the agent container, and the
# runner of a host-mode session asks the support container for it (docker exec,
# `mitm_env_vars`) and writes it into the session's environment file, so the
# agent on the machine gets the same variables, with the machine's paths.
#
# Source it; nothing runs until `mitm_env_vars` is called.
#
#   mitm_env_vars CA_PEM COMBINED_PEM SYSTEM_BUNDLE PROXY_HOST PROXY_PORT HTTP2_LOGGER
#
# COMBINED_PEM is empty when no combined bundle was made. Prints NAME=value lines.
# =============================================================================

mitm_env_vars() {
    local ca_pem="$1" combined_pem="$2" system_bundle="$3" proxy_host="$4" proxy_port="$5" http2_logger="$6"
    local proxy="http://${proxy_host}:${proxy_port}"

    printf '%s=%s\n' MITM_LOG_PATH "${MITM_LOG_PATH:-/var/log/mitm/http.log}"
    printf '%s=%s\n' MITM_LOG_MAX_BODY "${MITM_LOG_MAX_BODY:-0}"
    if [ -n "${MITM_TRACKED_DOMAINS+x}" ]; then
        printf '%s=%s\n' MITM_TRACKED_DOMAINS "$MITM_TRACKED_DOMAINS"
    fi

    printf '%s=%s\n' NODE_EXTRA_CA_CERTS "$ca_pem"
    if [ -n "$combined_pem" ]; then
        printf '%s=%s\n' SSL_CERT_FILE "$combined_pem"
        printf '%s=%s\n' CURL_CA_BUNDLE "$combined_pem"
        printf '%s=%s\n' REQUESTS_CA_BUNDLE "$combined_pem"
        printf '%s=%s\n' GIT_SSL_CAINFO "$combined_pem"
    else
        printf '%s=%s\n' SSL_CERT_FILE "$system_bundle"
    fi

    printf '%s=%s\n' HTTP_PROXY "$proxy"
    printf '%s=%s\n' HTTPS_PROXY "$proxy"
    printf '%s=%s\n' NO_PROXY "localhost,127.0.0.1,::1"
    printf '%s=%s\n' NODE_OPTIONS "${NODE_OPTIONS:+$NODE_OPTIONS }--require ${http2_logger}"
}
