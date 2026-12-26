defmodule Matara.Access do
  @moduledoc "Access tokens: issue, lookup, validity and revocation."

  alias Matara.Access.Scope
  alias Matara.Access.Tokens

  defdelegate system_scope, to: Scope, as: :system
  defdelegate worker_scope(principal), to: Scope, as: :worker
  defdelegate create_token(attrs), to: Tokens
  defdelegate revoke_token(token), to: Tokens
  defdelegate access_tokens(scope), to: Tokens
  defdelegate revoked_access_tokens(scope), to: Tokens
  defdelegate fetch_token_by_raw(raw), to: Tokens, as: :fetch_by_raw
  defdelegate fetch_token(scope, id), to: Tokens, as: :fetch
  defdelegate valid_token?(token), to: Tokens
end
