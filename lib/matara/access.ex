defmodule Matara.Access do
  @moduledoc "Access tokens: lookup and revocation notices."

  alias Matara.Access.AccessToken
  alias Matara.Access.Scope
  alias Matara.Access.Tokens

  defdelegate system_scope, to: Scope, as: :system
  defdelegate fetch_token_by_raw(raw), to: Tokens, as: :fetch_by_raw
  defdelegate fetch_token(id), to: Tokens, as: :fetch
  defdelegate subscribe_token_revoked(id), to: Tokens, as: :subscribe
  defdelegate unsubscribe_token_revoked(id), to: Tokens, as: :unsubscribe
  defdelegate token_issued_at(token), to: AccessToken, as: :issued_at
end
