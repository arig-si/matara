defmodule Matara.Access do
  @moduledoc "Access tokens: lookup and revocation notices."

  alias Matara.Access.Scope
  alias Matara.Access.Tokens

  defdelegate system_scope, to: Scope, as: :system
  defdelegate fetch_token_by_raw(raw), to: Tokens, as: :fetch_by_raw
  defdelegate fetch_token(id), to: Tokens, as: :fetch
end
