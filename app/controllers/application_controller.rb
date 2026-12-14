# frozen_string_literal: true

class ApplicationController < ActionController::Base
  include AuthConcern
  include FeatureGated

  helper_method :current_user, :true_user, :impersonated?

  # Only allow modern browsers supporting webp images, web push, badges, import maps, CSS nesting, and CSS :has.
  allow_browser versions: :modern
  before_action :underscore_params

  def append_info_to_payload(payload)
    super
    payload[:host] = request.host
    # The address Rails resolves through its trusted proxies, never the X-Real-IP
    # header: the load balancer passes that one on as the client wrote it. `ff`
    # stays the raw chain, whose left end is the client's to write as well.
    payload[:ip] = logged_ip
    payload[:ff] = request.env["HTTP_X_FORWARDED_FOR"]
    # Only a user this request already resolved: resolving one here would touch or
    # forget the session of a request that never asked who was signed in.
    return unless defined?(@current_user_session)

    payload[:user] = @current_user&.id
    payload[:impersonator] = @current_user_session&.impersonator_id
  end

  # `remote_ip` raises when Client-IP and X-Forwarded-For disagree. This runs for
  # every request, after the action: a header must not turn a served page into a 500,
  # nor leave the line without an address. Rack's `ip` ignores Client-IP and reads
  # X-Forwarded-For the same way.
  def logged_ip
    request.remote_ip
  rescue ActionDispatch::RemoteIp::IpSpoofAttackError
    request.ip
  end

  # A bare `?q=foo` (or `q[]=`) is not a ransack query; ignore it rather than dig into it.
  def q_params
    q = params[:q]
    q.respond_to?(:permit) ? q : {}
  end

  # Param paths whose hash values should not have keys underscored.
  # Override in subcontrollers: [[:mcpServer, :env], [:mcpServer, :headers]]
  def preserved_param_paths
    []
  end

  def underscore_params
    raw = preserved_param_paths.each_with_object({}) do |path, memo|
      value = params.dig(*path)
      memo[path] = value.to_unsafe_h if value.respond_to?(:to_unsafe_h)
    end

    params.deep_transform_keys! { |key| key.to_s.underscore }

    raw.each do |path, value|
      underscored = path.map { |s| s.to_s.underscore }
      target = params
      underscored[0..-2].each { |seg| target = target[seg] }
      target[underscored.last] = value
    end
  end

  private

  # The project whose page this is, for the `features` shared prop and for
  # FeatureGated; nil outside a project page (Web::Company::Projects::ApplicationController
  # overrides it), as `current_company` is nil without a company.
  def feature_project = nil

  # Versions are attributed to the person at the keyboard: an admin
  # impersonating a user edits as themselves in the history.
  def version_actor
    Versions::Actor.ui(true_user || current_user)
  end
end
