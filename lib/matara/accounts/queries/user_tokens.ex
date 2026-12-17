defmodule Matara.Accounts.Queries.UserTokens do
  @moduledoc false
  import Ecto.Query

  alias Matara.Accounts.UserToken

  # It is very important to keep the magic link token expiry short,
  # since someone with access to the email may take over the account.
  @magic_link_validity_in_minutes 15
  @change_email_validity_in_days 7
  @session_validity_in_days 14

  @doc """
  Checks if the token is valid and returns its underlying lookup query.

  The query returns the user found by the token, if any, along with the token's creation time.

  The token is valid if it matches the value in the database and it has
  not expired (after @session_validity_in_days).
  """
  def session(token, now) do
    from token in by_token_and_context(token, "session"),
      join: user in assoc(token, :user),
      where: token.inserted_at > datetime_add(^now, -@session_validity_in_days, "day"),
      select: {%{user | authenticated_at: token.authenticated_at}, token.inserted_at}
  end

  @doc """
  Checks if the token is valid and returns its underlying lookup query.

  If found, the query returns a tuple of the form `{user, token}`.

  The given token is valid if it matches its hashed counterpart in the
  database. This function also checks whether the token has expired. The context
  of a magic link token is always "login".
  """
  def magic_link(token, now) do
    case Base.url_decode64(token, padding: false) do
      {:ok, decoded_token} ->
        hashed_token = UserToken.hash(decoded_token)

        query =
          from token in by_token_and_context(hashed_token, "login"),
            join: user in assoc(token, :user),
            where:
              token.inserted_at > datetime_add(^now, -@magic_link_validity_in_minutes, "minute"),
            where: token.sent_to == user.email,
            select: {user, token}

        {:ok, query}

      :error ->
        :error
    end
  end

  @doc """
  Checks if the token is valid and returns its underlying lookup query.

  The query returns the user_token found by the token, if any.

  This is used to validate requests to change the user
  email.
  The given token is valid if it matches its hashed counterpart in the
  database and if it has not expired (after @change_email_validity_in_days).
  The context must always start with "change:".
  """
  def change_email(token, "change:" <> _ = context, now) do
    case Base.url_decode64(token, padding: false) do
      {:ok, decoded_token} ->
        hashed_token = UserToken.hash(decoded_token)

        query =
          from token in by_token_and_context(hashed_token, context),
            where: token.inserted_at > datetime_add(^now, -@change_email_validity_in_days, "day")

        {:ok, query}

      :error ->
        :error
    end
  end

  defp by_token_and_context(token, context) do
    from UserToken, where: [token: ^token, context: ^context]
  end
end
