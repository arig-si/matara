defmodule Matara.Accounts do
  @moduledoc """
  The Accounts context.
  """

  @behaviour Bodyguard.Policy

  import Ecto.Query, warn: false

  alias Matara.Access.AccessToken
  alias Matara.Access.Scope
  alias Matara.Access.Tokens
  alias Matara.Accounts.Queries
  alias Matara.Accounts.RuntimePrincipal
  alias Matara.Accounts.User
  alias Matara.Accounts.UserNotifier
  alias Matara.Accounts.UserPrincipal
  alias Matara.Accounts.UserToken
  alias Matara.Input
  alias Matara.Page
  alias Matara.Repo

  defdelegate authorize(action, scope, params), to: Matara.Accounts.Policy

  defdelegate parse_user_principal(principal), to: UserPrincipal, as: :from_principal
  defdelegate parse_runtime_principal(principal), to: RuntimePrincipal, as: :from_principal

  def authenticate_token(%AccessToken{} = token), do: token_scope(token)

  def authenticate_runtime_token(%AccessToken{id: token_id, principal: principal}) do
    with {:ok, %RuntimePrincipal{}} <- RuntimePrincipal.from_principal(principal),
         do: {:ok, %Scope{kind: :runtime, token_id: token_id}}
  end

  def scope_for_user(%User{} = user) do
    %Scope{kind: :user, subject_id: user.id, role: user.role, user: user}
  end

  def scope_for_user(nil), do: nil

  def refresh_scope(%Scope{kind: kind, subject_id: subject_id}, %AccessToken{} = token) do
    case token_scope(token) do
      {:ok, %Scope{kind: ^kind, subject_id: ^subject_id} = scope} -> {:ok, scope}
      {:ok, %Scope{}} -> {:error, :principal_mismatch}
      error -> error
    end
  end

  def refresh_scope(%Scope{kind: :system} = scope), do: {:ok, scope}

  def refresh_scope(%Scope{
        kind: :user,
        token_id: nil,
        subject_id: id,
        user: %User{id: id} = kept
      }) do
    with {:ok, user} <- fetch_user(id),
         do: {:ok, scope_for_user(%{user | authenticated_at: kept.authenticated_at})}
  end

  def refresh_scope(%Scope{}), do: {:error, :no_token}

  def list_users(scope, page) do
    with :ok <- Bodyguard.permit(__MODULE__, :list_users, scope) do
      Page.paginate(User, :id, page, &user_metadata/1)
    end
  end

  def generate_password,
    do: 24 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)

  def create_user(scope, attrs) do
    with :ok <- Bodyguard.permit(__MODULE__, :create_user, scope), do: insert_user(attrs)
  end

  @doc "Adds a user from a trusted local process."
  def add_user(attrs) do
    with {:ok, user} <- insert_user(attrs),
         do: {:ok, Map.put(user_metadata(user), :password, user.password)}
  end

  def get_user!(scope, id) do
    user = Repo.get!(User, id)

    if Bodyguard.permit?(__MODULE__, :get_user, scope, user),
      do: user,
      else: raise(Ecto.NoResultsError, queryable: User)
  end

  def user_exists?(id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> Repo.exists?(from user in User, where: user.id == ^id)
      :error -> false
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
             |> confirm_changeset()
             |> Repo.insert(),
           {:ok, %{token: token}} <- create_token(%UserPrincipal{user_id: owner.id}) do
        {:ok, %{email: owner.email, token: token}}
      end
    end)
  end

  defp lock_bootstrap do
    Repo.query!("LOCK TABLE users IN SHARE ROW EXCLUSIVE MODE")

    if Repo.exists?(from user in User, where: user.role in [:owner, :admin]),
      do:
        Input.invalid_input(
          :role,
          "has already been taken"
        ),
      else: :ok
  end

  def create_access_token(scope, attrs) do
    notify? = not Repo.in_transaction?()

    with :ok <- Bodyguard.permit(__MODULE__, :create_access_token, scope),
         {:ok, %{subject_id: id}} <- Input.parse_input(attrs, kind: ["user"], subject_id: :id),
         {:ok, {issued, revoked_ids}} <- Repo.transact(fn -> rotate_for_owner(scope, id) end) do
      if notify?, do: Enum.each(revoked_ids, &Tokens.notify_revoked/1)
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

    if id in ids,
      do: replace_user_token(id),
      else: Input.invalid_input(:subject_id, "does not exist")
  end

  @doc "Replaces a user's bearer credential from a trusted local process."
  def issue_user_token(email) do
    Repo.transact(fn ->
      target = Repo.one(from user in User, where: user.email == ^email, lock: "FOR UPDATE")

      with {:ok, user} <- found_by_email(target),
           {:ok, {issued, _revoked_ids}} <- replace_user_token(user.id) do
        {:ok, issued}
      end
    end)
  end

  defp replace_user_token(id) do
    {_, revoked_ids} =
      Repo.delete_all(
        from token in AccessToken,
          where: token.principal == ^UserPrincipal.to_principal(%UserPrincipal{user_id: id}),
          select: token.id
      )

    with {:ok, issued} <- create_token(%UserPrincipal{user_id: id}) do
      {:ok, {issued, revoked_ids}}
    end
  end

  @doc "Issues an install-wide Runtime credential from a trusted local process."
  def issue_runtime_token(owner_email) do
    Repo.transact(fn ->
      owner = Repo.one(from user in User, where: user.email == ^owner_email, lock: "FOR SHARE")

      case owner do
        %User{role: :owner} -> create_token(%RuntimePrincipal{})
        _ -> {:error, :forbidden}
      end
    end)
  end

  def delete_access_token(scope, %AccessToken{} = token) do
    outermost? = not Repo.in_transaction?()

    with :ok <- Bodyguard.permit(__MODULE__, :delete_access_token, scope, token),
         {:delete, :ok} <- {:delete, Tokens.delete(token.id)} do
      if outermost?, do: Tokens.notify_revoked(token.id)
      {:ok, token}
    else
      ## Database getters
      {:delete, {:error, :not_found}} -> {:error, :token_not_found}
      error -> error
    end
  end

  defp token_scope(%AccessToken{id: token_id, principal: principal}) do
    with {:ok, %UserPrincipal{user_id: id}} <- UserPrincipal.from_principal(principal),
         {:ok, user} <- fetch_user(id),
         do: {:ok, %{scope_for_user(user) | token_id: token_id}}
  end

  defp fetch_user(id) do
    case Repo.fetch(User, id) do
      {:ok, user} -> {:ok, user}
      {:error, :not_found} -> {:error, :user_not_found}
    end
  end

  defp create_token(%UserPrincipal{} = principal),
    do: Tokens.create(%AccessToken{principal: UserPrincipal.to_principal(principal)})

  defp create_token(%RuntimePrincipal{} = principal),
    do: Tokens.create(%AccessToken{principal: RuntimePrincipal.to_principal(principal)})

  defp insert_user(attrs) do
    password = generate_password()

    changeset =
      %User{}
      |> User.user_changeset(attrs)
      |> User.password_changeset(%{password: password})
      |> confirm_changeset()

    with {:ok, user} <- Repo.insert(changeset), do: {:ok, %{user | password: password}}
  end

  defp confirm_changeset(user),
    do: User.confirm_changeset(user, %{confirmed_at: DateTime.utc_now(:second)})

  defp user_metadata(user), do: Map.take(user, [:id, :email, :role])

  defp found_by_email(nil), do: Input.invalid_input(:email, "does not exist")
  defp found_by_email(user), do: {:ok, user}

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

  def user_emails(ids),
    do:
      from(user in User, where: user.id in ^ids, select: {user.id, user.email})
      |> Repo.all()
      |> Map.new()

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
    DateTime.after?(ts, DateTime.shift(DateTime.utc_now(), minute: minutes))
  end

  def sudo_mode?(_user, _minutes), do: false

  @doc """
  Returns an `%Ecto.Changeset{}` for the change email form.

  ## Examples

      iex> change_user_email(user)
      %Ecto.Changeset{data: %User{}}

  """

  ## Session

  def change_user_email(user, attrs \\ %{}) do
    User.email_changeset(user, attrs, validate_unique: false)
  end

  @doc """
  Updates the user email using the given token.

  If the token matches, the user email is updated and the token is deleted.
  """
  def update_user_email(user, token) do
    context = "change:#{user.email}"

    Repo.transact(fn ->
      with {:ok, query} <- Queries.UserTokens.change_email(token, context, DateTime.utc_now()),
           %UserToken{sent_to: email} <- Repo.one(query),
           {:ok, user} <- Repo.update(User.email_changeset(user, %{email: email})) do
        Repo.delete_all(from(UserToken, where: [user_id: ^user.id, context: ^context]))
        {:ok, user}
      else
        invalid when invalid in [:error, nil] -> {:error, :invalid_token}
        {:error, _changeset} = error -> error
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

  @doc """
  Generates a session token.
  """
  def generate_user_session_token(user) do
    {token, user_token} = UserToken.build_session_token(user, DateTime.utc_now(:second))
    Repo.insert!(user_token)
    token
  end

  @doc """
  Gets the user with the given signed token.

  If the token is valid `{user, token_inserted_at}` is returned, otherwise `nil` is returned.
  """
  def get_user_by_session_token(token) do
    Repo.one(Queries.UserTokens.session(token, DateTime.utc_now()))
  end

  @doc """
  Gets the user with the given magic link token.
  """
  def get_user_by_magic_link_token(token) do
    with {:ok, query} <- Queries.UserTokens.magic_link(token, DateTime.utc_now()),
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

  ## Token helper

  def login_user_by_magic_link(token) do
    {:ok, query} = Queries.UserTokens.magic_link(token, DateTime.utc_now())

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
        |> confirm_changeset()
        |> update_user_and_delete_all_tokens()

      {user, token} ->
        Repo.delete!(token)
        {:ok, {user, []}}

      nil ->
        {:error, :not_found}
    end
  end

  @doc """
  Sends a confirmation link to the new address. The email changes only once
  the link is used.
  """
  def request_user_email_change(%User{} = user, attrs, update_email_url_fun)
      when is_function(update_email_url_fun, 1) do
    changeset =
      user
      |> User.email_changeset(attrs)
      |> Ecto.Changeset.unsafe_validate_unique(:email, Repo)

    with {:ok, changed_user} <- Ecto.Changeset.apply_action(changeset, :insert) do
      deliver_user_update_email_instructions(changed_user, user.email, update_email_url_fun)

      {:ok, changeset}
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
