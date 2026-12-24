defmodule MataraOps.Release do
  @moduledoc "Database commands for the Matara release."

  alias Matara.Accounts
  alias Matara.Repo

  def migrate do
    load_app!()

    for repo <- Application.fetch_env!(:matara, :ecto_repos) do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))
    end
  end

  def first_owner([email]) do
    load_app!()
    {:ok, _} = Application.ensure_all_started(:bcrypt_elixir)

    run_command(fn _repo -> bootstrap_owner(email) end)
  end

  def add_user([email]), do: add_user([email, "viewer"])

  def add_user([email, role]) do
    load_app!()

    run_command(fn _repo ->
      case Accounts.add_user(%{email: email, role: role}) do
        {:ok, user} ->
          {:ok, "Email: #{user.email}\nRole: #{user.role}\nPassword: #{user.password}"}

        {:error, %Ecto.Changeset{errors: errors}} ->
          {:error,
           "Could not add user. Check #{errors |> Keyword.keys() |> Enum.uniq() |> Enum.join(", ")}."}
      end
    end)
  end

  def user_token([email]) do
    load_app!()

    run_command(fn _repo ->
      case Accounts.issue_user_token(email) do
        {:ok, %{token: token}} -> {:ok, token}
        {:error, %Ecto.Changeset{}} -> {:error, "No user has that email address."}
      end
    end)
  end

  def reencrypt_secrets do
    load_app!()

    run_command(fn _repo ->
      case MataraOps.Secrets.reencrypt_all() do
        {:ok, count} ->
          {:ok,
           "Re-encrypted #{count} Floor secrets, Extension keys and Extension storage values " <>
             "with the current MATARA_SECRETS_KEY."}

        {:error, count} ->
          {:error,
           "#{count} Floor secrets, Extension keys or Extension storage values can be read with neither MATARA_SECRETS_KEY nor MATARA_SECRETS_KEY_PREVIOUS. Nothing was changed."}
      end
    end)
  end

  @doc false
  def run_command(command, startup_error \\ nil) do
    case Ecto.Migrator.with_repo(Repo, command) do
      {:ok, {:ok, :written}, _} -> :ok
      {:ok, {:ok, credentials}, _} -> IO.puts(credentials)
      {:ok, {:error, reason}, _} when is_atom(reason) or is_binary(reason) -> abort(reason)
      {:error, _} when is_binary(startup_error) -> abort(startup_error)
      {:error, _} = error -> raise MatchError, term: error
    end
  end

  defp abort(reason) do
    IO.puts(:stderr, error_message(reason))
    System.halt(1)
  end

  defp error_message(:forbidden), do: "OWNER_EMAIL must identify an existing owner."

  defp error_message(reason) when is_atom(reason),
    do: "Could not write runtime token: #{:file.format_error(reason)}"

  defp error_message(message), do: message

  @doc false
  def bootstrap_owner(email) do
    password = Accounts.generate_password()

    case Accounts.bootstrap_owner(email, password) do
      {:ok, %{email: email, token: token}} ->
        {:ok, "Email: #{email}\nPassword: #{password}\nToken: #{token}"}

      {:error, %Ecto.Changeset{errors: [role: _]}} ->
        {:error,
         "This installation already has an owner or admin. Use bin/add-user to add another user."}

      {:error, %Ecto.Changeset{}} ->
        {:error, "Provide a valid email address that is not already registered."}
    end
  end

  defp load_app! do
    {:ok, _} = Application.ensure_all_started(:ssl)

    :ok = Application.ensure_loaded(:matara)
  end
end
