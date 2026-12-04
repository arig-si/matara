defmodule Matara.Accounts do
  @moduledoc """
  The Accounts context.
  """

  import Ecto.Query, warn: false
  alias Matara.Repo

  alias Matara.Access.{AccessToken, Scope}
  alias Matara.Accounts.{User, UserNotifier, UserToken}

  alias Matara.Work.{Access, Actions, Approvals, Input, Item, Page, Transaction}

  @doc "Authenticates a bearer credential and resolves its current principal."
  def authenticate_token(raw) when is_binary(raw) and byte_size(raw) == 43 do
    AccessToken
    |> Repo.get_by(digest: token_digest(raw))
    |> token_scope()
  end

  def authenticate_token(_raw), do: {:error, :unauthenticated}

  @doc "Creates a scope for a user authenticated through the generated session."
  def scope_for_user(%User{} = user) do
    %Scope{kind: :person, subject_id: user.id, role: user.role, user: user}
  end

  def scope_for_user(nil), do: nil

  @doc "Reloads the principal and checks that its bearer credential, if any, is still valid."
  def refresh_scope(%Scope{token_id: token_id, kind: kind, subject_id: subject_id})
      when not is_nil(token_id) do
    case find(AccessToken, token_id) do
      %AccessToken{kind: ^kind, subject_id: ^subject_id} = token -> token_scope(token)
      _ -> {:error, :unauthenticated}
    end
  end

  def refresh_scope(%Scope{kind: :system} = scope), do: {:ok, scope}

  def refresh_scope(%Scope{kind: :person, token_id: nil, subject_id: id, user: %User{id: id}}) do
    case find(User, id) do
      %User{} = user -> {:ok, scope_for_user(user)}
      nil -> {:error, :unauthenticated}
    end
  end

  def refresh_scope(_scope), do: {:error, :unauthenticated}

  def list_people(scope, page) do
    with {:ok, _owner} <- authorized_owner(scope) do
      Page.list(User, :id, page, &person_metadata/1)
    end
  end

  def create_person(scope, attrs) do
    with {:ok, _owner} <- authorized_owner(scope), do: add_person(attrs)
  end

  @doc "Adds a person from a trusted local process."
  def add_person(attrs) do
    with {:ok, user} <- %User{} |> User.person_changeset(attrs) |> Repo.insert() do
      {:ok, person_metadata(user)}
    end
  end

  def get_person(scope, id) do
    with {:ok, scope} <- refresh_scope(scope),
         {:ok, user} <- found(find(User, id)),
         true <- person_visible?(scope, user.id) do
      {:ok, person_metadata(user)}
    else
      false -> {:error, :not_found}
      error -> error
    end
  end

  def get_person_by_email(scope, email) do
    with {:ok, scope} <- refresh_scope(scope),
         {:ok, user} <- found(get_user_by_email(email)),
         true <- person_visible?(scope, user.id) do
      {:ok, person_metadata(user)}
    else
      false -> {:error, :not_found}
      error -> error
    end
  end

  @doc "Creates the first owner and their bearer token from a trusted local process."
  def bootstrap_owner(email, password) do
    Repo.transact(fn ->
      with :ok <- lock_bootstrap(),
           {:ok, owner} <-
             %User{role: :owner}
             |> User.email_changeset(%{email: email})
             |> User.password_changeset(%{password: password})
             |> User.confirm_changeset()
             |> Repo.insert(),
           {:ok, %{token: token}} <-
             insert_token(%AccessToken{kind: :person, subject_id: owner.id}) do
        {:ok, %{email: owner.email, token: token}}
      end
    end)
  end

  defp lock_bootstrap do
    Repo.query!("LOCK TABLE users IN SHARE ROW EXCLUSIVE MODE")

    if Repo.exists?(from user in User, where: user.role in [:owner, :admin]),
      do: {:error, :conflict},
      else: :ok
  end

  def issue_token(scope, attrs) do
    notify? = not Repo.in_transaction?()

    with {:ok, owner} <- authorized_owner(scope),
         {:ok, %{subject_id: id}} <- AccessToken.person_subject(attrs),
         {:ok, {issued, revoked_ids}} <- Repo.transact(fn -> rotate_for_owner(owner, id) end) do
      if notify?, do: Enum.each(revoked_ids, &notify_revoked/1)
      {:ok, issued}
    end
  end

  defp rotate_for_owner(owner, id) do
    # Lock in ID order because Owners can rotate each other's credentials.
    ids =
      Repo.all(
        from user in User,
          where: user.id in ^[owner.subject_id, id],
          order_by: user.id,
          lock: "FOR UPDATE",
          select: user.id
      )

    with {:ok, _owner} <- authorized_owner(owner),
         true <- id in ids do
      replace_person_token(id)
    else
      false -> {:error, :not_found}
      error -> error
    end
  end

  @doc "Replaces a person's bearer credential from a trusted local process."
  def issue_person_token(email) do
    Repo.transact(fn ->
      target = Repo.one(from user in User, where: user.email == ^email, lock: "FOR UPDATE")

      with {:ok, user} <- found(target),
           {:ok, {issued, _revoked_ids}} <- replace_person_token(user.id) do
        {:ok, issued}
      end
    end)
  end

  defp replace_person_token(id) do
    {_, revoked_ids} =
      Repo.delete_all(
        from token in AccessToken,
          where: token.kind == :person and token.subject_id == ^id,
          select: token.id
      )

    with {:ok, issued} <- insert_token(%AccessToken{kind: :person, subject_id: id}) do
      {:ok, {issued, revoked_ids}}
    end
  end

  @doc "Issues an install-wide Runtime credential from a trusted local process."
  def issue_runtime_token(owner_email) do
    Repo.transact(fn ->
      owner = Repo.one(from user in User, where: user.email == ^owner_email, lock: "FOR SHARE")

      case owner do
        %User{role: :owner} -> insert_token(%AccessToken{kind: :runtime})
        _ -> {:error, :forbidden}
      end
    end)
  end

  @doc "Issues a Work Item bearer credential bound to a Runtime-assigned launch."
  def mint_runner_token(scope, item_id, attrs) do
    Repo.transact(fn ->
      with {:ok, scope} <- refresh_scope(scope),
           :ok <- Access.runtime(scope),
           {:ok, item} <- Access.item_for(scope, item_id, :runtime),
           {:ok, _order} <- Transaction.lock(item.order_id),
           {:ok, scope} <- refresh_scope(scope),
           {:ok, item} <- Access.item_for(scope, item.id, :runtime),
           :ok <- Actions.require_open_state(item, "mint a runner token"),
           {:ok, %{run: run}} <- Input.parse(attrs, run: :positive) do
        insert_token(%AccessToken{kind: :runner, subject_id: item.id, run: run})
      end
    end)
  end

  defp insert_token(token) do
    raw = :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)

    with {:ok, token} <- Repo.insert(%{token | digest: token_digest(raw)}) do
      {:ok, %{id: token.id, token: raw}}
    end
  end

  def subscribe_token(id), do: Phoenix.PubSub.subscribe(Matara.PubSub, token_topic(id))
  def unsubscribe_token(id), do: Phoenix.PubSub.unsubscribe(Matara.PubSub, token_topic(id))

  def revoke_token(scope, id) do
    outermost? = not Repo.in_transaction?()

    with {:ok, scope} <- refresh_scope(scope),
         {:ok, token} <- visible_token(scope, id),
         :ok <- require_admin(scope),
         {:ok, token} <- revoke(scope, token) do
      if outermost?, do: notify_revoked(token.id)
      {:ok, token_metadata(token)}
    end
  end

  defp revoke(scope, %AccessToken{kind: :runner, subject_id: item_id} = token) do
    Transaction.run(scope, nil, fn ->
      with {:ok, item} <- Access.item(scope, item_id),
           {:ok, order} <- Transaction.lock(item.order_id),
           {:ok, scope} <- refresh_scope(scope),
           :ok <- require_admin(scope),
           {:ok, item} <- Access.item(scope, item_id),
           {:ok, token} <- delete_token(token) do
        {:ok, order, token, Approvals.retire_token(item, token.id)}
      end
    end)
  end

  defp revoke(_scope, token), do: delete_token(token)

  defp delete_token(token) do
    case Repo.delete_all(from stored in AccessToken, where: stored.id == ^token.id) do
      {1, _} -> {:ok, token}
      {0, _} -> {:error, :not_found}
    end
  end

  defp notify_revoked(id),
    do: Phoenix.PubSub.broadcast(Matara.PubSub, token_topic(id), :token_revoked)

  defp token_topic(id), do: "access-token:#{id}"

  defp token_scope(%AccessToken{kind: :person, subject_id: id, id: token_id}) do
    case find(User, id) do
      %User{} = user -> {:ok, %{scope_for_user(user) | token_id: token_id}}
      nil -> {:error, :unauthenticated}
    end
  end

  defp token_scope(%AccessToken{kind: :runtime, subject_id: nil, id: token_id}),
    do: {:ok, %Scope{kind: :runtime, token_id: token_id}}

  defp token_scope(%AccessToken{kind: :runner, subject_id: id, id: token_id, run: run}) do
    item =
      Repo.one(
        from item in Item,
          where: item.id == ^id,
          select: map(item, [:state, :wanted, :station_id])
      )

    with %{station_id: station_id} <- item,
         true <- within_runner_lifetime?(item) do
      {:ok,
       %Scope{
         kind: :runner,
         subject_id: id,
         station_id: station_id,
         token_id: token_id,
         run: run
       }}
    else
      _ -> {:error, :unauthenticated}
    end
  end

  defp token_scope(nil), do: {:error, :unauthenticated}

  defp within_runner_lifetime?(item) do
    if Item.final?(item) do
      with %{"value" => "stopped", "since" => since} when is_binary(since) <- item.wanted,
           {:ok, stopped_at, _offset} <- DateTime.from_iso8601(since) do
        DateTime.before?(DateTime.utc_now(), DateTime.add(stopped_at, 1, :hour))
      else
        _ -> false
      end
    else
      true
    end
  end

  defp person_visible?(scope, id),
    do: Scope.admin?(scope) or (scope.kind == :person and scope.subject_id == id)

  defp visible_token(scope, id) do
    case find(AccessToken, id) do
      %AccessToken{} = token ->
        if Scope.admin?(scope) or
             (scope.kind == :person and token.kind == :person and
                scope.subject_id == token.subject_id) do
          {:ok, token}
        else
          {:error, :not_found}
        end

      nil ->
        {:error, :not_found}
    end
  end

  defp person_metadata(user), do: Map.take(user, [:id, :email, :role])

  defp token_metadata(token), do: Map.take(token, [:id, :kind, :subject_id])

  defp find(schema, id) do
    case Input.parse_id(id) do
      {:ok, id} -> Repo.get(schema, id)
      :error -> nil
    end
  end

  defp found(nil), do: {:error, :not_found}
  defp found(record), do: {:ok, record}

  defp authorized_owner(scope) do
    case refresh_scope(scope) do
      {:ok, %Scope{kind: :person, role: :owner} = owner} -> {:ok, owner}
      {:ok, _scope} -> {:error, :forbidden}
      error -> error
    end
  end

  defp require_admin(scope) do
    if Scope.admin?(scope), do: :ok, else: {:error, :forbidden}
  end

  defp token_digest(raw), do: :crypto.hash(:sha256, raw)

  ## Database getters

  @doc """
  Gets a user by email.

  ## Examples

      iex> get_user_by_email("foo@example.com")
      %User{}

      iex> get_user_by_email("unknown@example.com")
      nil

  """
  def get_user_by_email(email) when is_binary(email) do
    Repo.get_by(User, email: email)
  end

  @doc """
  Gets a user by email and password.

  ## Examples

      iex> get_user_by_email_and_password("foo@example.com", "correct_password")
      %User{}

      iex> get_user_by_email_and_password("foo@example.com", "invalid_password")
      nil

  """
  def get_user_by_email_and_password(email, password)
      when is_binary(email) and is_binary(password) do
    user = Repo.get_by(User, email: email)
    if User.valid_password?(user, password), do: user
  end

  @doc """
  Checks whether the user is in sudo mode.

  The user is in sudo mode when the last authentication was done no further
  than 20 minutes ago. The limit can be given as second argument in minutes.
  """
  def sudo_mode?(user, minutes \\ -20)

  def sudo_mode?(%User{authenticated_at: ts}, minutes) when is_struct(ts, DateTime) do
    DateTime.after?(ts, DateTime.utc_now() |> DateTime.add(minutes, :minute))
  end

  def sudo_mode?(_user, _minutes), do: false

  @doc """
  Returns an `%Ecto.Changeset{}` for changing the user email.

  See `Matara.Accounts.User.email_changeset/3` for a list of supported options.

  ## Examples

      iex> change_user_email(user)
      %Ecto.Changeset{data: %User{}}

  """
  def change_user_email(user, attrs \\ %{}, opts \\ []) do
    User.email_changeset(user, attrs, opts)
  end

  @doc """
  Updates the user email using the given token.

  If the token matches, the user email is updated and the token is deleted.
  """
  def update_user_email(user, token) do
    context = "change:#{user.email}"

    Repo.transact(fn ->
      with {:ok, query} <- UserToken.verify_change_email_token_query(token, context),
           %UserToken{sent_to: email} <- Repo.one(query),
           {:ok, user} <- Repo.update(User.email_changeset(user, %{email: email})),
           {_count, _result} <-
             Repo.delete_all(from(UserToken, where: [user_id: ^user.id, context: ^context])) do
        {:ok, user}
      else
        _ -> {:error, :transaction_aborted}
      end
    end)
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for changing the user password.

  See `Matara.Accounts.User.password_changeset/3` for a list of supported options.

  ## Examples

      iex> change_user_password(user)
      %Ecto.Changeset{data: %User{}}

  """
  def change_user_password(user, attrs \\ %{}, opts \\ []) do
    User.password_changeset(user, attrs, opts)
  end

  @doc """
  Updates the user password.

  Returns a tuple with the updated user, as well as a list of expired tokens.

  ## Examples

      iex> update_user_password(user, %{password: ...})
      {:ok, {%User{}, [...]}}

      iex> update_user_password(user, %{password: "too short"})
      {:error, %Ecto.Changeset{}}

  """
  def update_user_password(user, attrs) do
    user
    |> User.password_changeset(attrs)
    |> update_user_and_delete_all_tokens()
  end

  ## Session

  @doc """
  Generates a session token.
  """
  def generate_user_session_token(user) do
    {token, user_token} = UserToken.build_session_token(user)
    Repo.insert!(user_token)
    token
  end

  @doc """
  Gets the user with the given signed token.

  If the token is valid `{user, token_inserted_at}` is returned, otherwise `nil` is returned.
  """
  def get_user_by_session_token(token) do
    {:ok, query} = UserToken.verify_session_token_query(token)
    Repo.one(query)
  end

  @doc """
  Gets the user with the given magic link token.
  """
  def get_user_by_magic_link_token(token) do
    with {:ok, query} <- UserToken.verify_magic_link_token_query(token),
         {user, _token} <- Repo.one(query) do
      user
    else
      _ -> nil
    end
  end

  @doc """
  Logs the user in by magic link.

  There are three cases to consider:

  1. The user has already confirmed their email. They are logged in
     and the magic link is expired.

  2. The user has not confirmed their email and no password is set.
     In this case, the user gets confirmed, logged in, and all tokens -
     including session ones - are expired. In theory, no other tokens
     exist but we delete all of them for best security practices.

  3. The user has not confirmed their email but a password is set.
     This cannot happen in the default implementation but may be the
     source of security pitfalls. See the "Mixing magic link and password registration" section of
     `mix help phx.gen.auth`.
  """
  def login_user_by_magic_link(token) do
    {:ok, query} = UserToken.verify_magic_link_token_query(token)

    case Repo.one(query) do
      # Prevent session fixation attacks by disallowing magic links for unconfirmed users with password
      {%User{confirmed_at: nil, hashed_password: hash}, _token} when not is_nil(hash) ->
        raise """
        magic link log in is not allowed for unconfirmed users with a password set!

        This cannot happen with the default implementation, which indicates that you
        might have adapted the code to a different use case. Please make sure to read the
        "Mixing magic link and password registration" section of `mix help phx.gen.auth`.
        """

      {%User{confirmed_at: nil} = user, _token} ->
        user
        |> User.confirm_changeset()
        |> update_user_and_delete_all_tokens()

      {user, token} ->
        Repo.delete!(token)
        {:ok, {user, []}}

      nil ->
        {:error, :not_found}
    end
  end

  @doc ~S"""
  Delivers the update email instructions to the given user.

  ## Examples

      iex> deliver_user_update_email_instructions(user, current_email, &url(~p"/users/settings/confirm-email/#{&1}"))
      {:ok, %{to: ..., body: ...}}

  """
  def deliver_user_update_email_instructions(%User{} = user, current_email, update_email_url_fun)
      when is_function(update_email_url_fun, 1) do
    {encoded_token, user_token} = UserToken.build_email_token(user, "change:#{current_email}")

    Repo.insert!(user_token)
    UserNotifier.deliver_update_email_instructions(user, update_email_url_fun.(encoded_token))
  end

  @doc """
  Delivers the magic link login instructions to the given user.
  """
  def deliver_login_instructions(%User{} = user, magic_link_url_fun)
      when is_function(magic_link_url_fun, 1) do
    {encoded_token, user_token} = UserToken.build_email_token(user, "login")
    Repo.insert!(user_token)
    UserNotifier.deliver_login_instructions(user, magic_link_url_fun.(encoded_token))
  end

  @doc """
  Deletes the signed token with the given context.
  """
  def delete_user_session_token(token) do
    Repo.delete_all(from(UserToken, where: [token: ^token, context: "session"]))
    :ok
  end

  ## Token helper

  defp update_user_and_delete_all_tokens(changeset) do
    Repo.transact(fn ->
      with {:ok, user} <- Repo.update(changeset) do
        tokens_to_expire = Repo.all_by(UserToken, user_id: user.id)

        Repo.delete_all(from(t in UserToken, where: t.id in ^Enum.map(tokens_to_expire, & &1.id)))

        {:ok, {user, tokens_to_expire}}
      end
    end)
  end
end
