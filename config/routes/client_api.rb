# frozen_string_literal: true

# The API Aixle's own apps call with an OAuth grant of the `cli` scope
# (docs/design/client-api.md). Bearer only; no cookie is read here.
namespace :api, defaults: { format: :json } do
  namespace :client do
    namespace :v1 do
      resource :me, only: :show, controller: "me"
      resources :companies, only: :index, param: :slug do
        resources :projects, only: :index, module: :companies
      end
      resources :notifications, only: %i[index update]
    end
  end
end
