defmodule Matara.Repo.Migrations.NameTokenPrincipals do
  use Ecto.Migration

  def up do
    alter table(:access_tokens) do
      add :principal, :text
    end

    execute "UPDATE access_tokens SET principal = 'user:' || subject_id WHERE kind = 'person'"
    execute "UPDATE access_tokens SET principal = 'runtime:' WHERE kind = 'runtime'"

    flush()
    name_runner_tokens()

    drop constraint(:access_tokens, :valid_token_kind)

    alter table(:access_tokens) do
      modify :principal, :text, null: false
      remove :kind
      remove :subject_id
      remove :run
    end
  end

  def down do
    raise Ecto.MigrationError,
      message: "Token principals cannot be split back; restore a backup taken before the upgrade"
  end

  defp name_runner_tokens do
    %{rows: rows} =
      repo().query!("SELECT id, subject_id, run FROM access_tokens WHERE kind = 'runner'")

    for [id, subject_id, run] <- rows do
      item_id = TypeID.from_uuid_bytes!("wi", subject_id)
      principal = if run, do: "runner:#{item_id}/#{run}", else: "runner:#{item_id}"
      repo().query!("UPDATE access_tokens SET principal = $1 WHERE id = $2", [principal, id])
    end
  end
end
