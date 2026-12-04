defmodule MataraOps.RuntimeToken do
  @moduledoc false

  alias Matara.Accounts
  alias MataraOps.Release

  def issue(owner_email, path) do
    Release.run_command(
      &issue_and_write(&1, owner_email, path),
      "Could not start the release repository."
    )
  end

  defp issue_and_write(repo, owner_email, path) do
    repo.transact(fn ->
      with {:ok, %{token: token}} <- Accounts.issue_runtime_token(owner_email),
           {:ok, file} <- File.open(path, [:write, :exclusive]) do
        written =
          with :ok <- File.chmod(path, 0o600) do
            IO.binwrite(file, [token, "\n"])
          end

        closed = File.close(file)

        with :ok <- written, :ok <- closed do
          {:ok, :written}
        else
          error ->
            File.rm(path)
            error
        end
      end
    end)
  end
end
