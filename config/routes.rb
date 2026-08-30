Rails.application.routes.draw do
  get "/health", to: "health#show"
  get "/stats",  to: "stats#show"
  resources :push_events, only: %i[index show], param: :id
  root to: "stats#show"
end
