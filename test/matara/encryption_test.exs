defmodule Matara.EncryptionTest do
  use Matara.DataCase, async: true

  import Matara.AcceptanceFixtures, only: [owner_fixture: 0]

  alias Matara.Accounts
  alias Matara.CrossContext
  alias Matara.Extensions
  alias Matara.Extensions.Extension
  alias Matara.Floors
  alias Matara.Floors.Secret
  alias Matara.Repo

  @floor_ciphertext "XCP.0Wg4_PFQk5PfswrWClh9lGY84lAEVTX2X5jQj-yQ3s9mqoFqECjUXw02HxrgrjMH2cxwVZSROhjOcEAenkolC62GcTdr6xyRwpLXTTRzI7_MfqaxsH3NBQ"
  @extension_ciphertext "XCP.RBwQK0Il60ioBMEtwFn6g-28dqMZAsSiGehExmcwNiUWlsHB1JE1AOGy3E_F0j0QKInMkNA6wzCu_4unqQEfZZp25JhT-nb0orUuCoxWIjFjD73iPNaZGvyxsX-4pXcDb2-62B0AgR4g"

  test "reads a Floor secret stored before Matara.Encryption" do
    {owner, _token} = owner_fixture()
    scope = Accounts.scope_for_user(owner)
    {:ok, floor} = CrossContext.create_floor(scope, %{"name" => "Stored secrets"})

    Repo.insert!(%Secret{
      floor_id: floor.id,
      name: "crm-token",
      ciphertext: @floor_ciphertext,
      last_set_at: DateTime.utc_now(:microsecond)
    })

    assert Floors.resolve_secret_headers(floor.id, %{
             "Authorization" => %{"secret" => "crm-token"}
           }) ==
             {:ok, [{"authorization", "floor-value-written-before"}]}
  end

  test "reads an Extension key stored before Matara.Encryption" do
    Repo.insert!(%Extension{
      identifier: "com.example.stored",
      title: "Keyed",
      websocket_url: "ws://x.test",
      ciphertext: @extension_ciphertext,
      registered_at: DateTime.utc_now(:microsecond)
    })

    assert [%{identifier: "com.example.stored", key: key}] =
             Extensions.Registrations.connection_targets()

    assert key.() == String.duplicate("A", 43)
  end
end
