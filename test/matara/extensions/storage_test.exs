defmodule Matara.Extensions.StorageTest do
  use Matara.DataCase, async: true

  import ExUnit.CaptureLog

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.Extensions
  alias Matara.Extensions.Redacted
  alias Matara.Extensions.Storage
  alias Matara.Extensions.StorageEntry

  @identifier "com.example.storage"
  @other "com.example.storage-other"
  @registration %{"websocket_url" => "ws://storage.example/matara"}

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    {:ok, _registered} = Extensions.register(owner, @identifier, @registration)
    {:ok, _registered} = Extensions.register(owner, @other, @registration)
    %{owner: owner}
  end

  defp call(method, params, identifier \\ @identifier) do
    with {:ok, result} <- Storage.handle_request(identifier, method, params),
         do: {:ok, Redacted.reveal(result)}
  end

  defp set(key, value, extra \\ %{}, identifier \\ @identifier),
    do: call("storage/set", Map.merge(%{"key" => key, "value" => value}, extra), identifier)

  defp get(key, identifier \\ @identifier), do: call("storage/get", %{"key" => key}, identifier)

  defp keys(prefix \\ "", identifier \\ @identifier) do
    {:ok, %{entries: entries}} = call("storage/list", %{"prefix" => prefix}, identifier)
    Enum.map(entries, & &1.key)
  end

  test "keeps any JSON value, a stored null apart from an unset key" do
    for value <- [%{"a" => [1, %{"b" => nil}]}, [], "text", "nul \u0000", 1, 1.5, false, nil] do
      assert set("app", value) == {:ok, %{}}
      assert get("app") == {:ok, %{value: value, secret: false}}
    end

    assert get("unset") == {:ok, nil}
  end

  test "setting a key again replaces its value and its flag" do
    set("app", "first", %{"secret" => true})
    assert get("app") == {:ok, %{value: "first", secret: true}}

    set("app", "second")
    assert get("app") == {:ok, %{value: "second", secret: false}}
  end

  test "setting a key again keeps when it was created" do
    set("app", 1)
    %{inserted_at: inserted_at, updated_at: updated_at} = Repo.one!(StorageEntry)
    set("app", 2)

    assert %{inserted_at: ^inserted_at} = entry = Repo.one!(StorageEntry)
    assert DateTime.after?(entry.updated_at, updated_at)
  end

  test "stores the value encrypted" do
    set("app", "plain-value")

    assert [%StorageEntry{ciphertext: ciphertext}] = Repo.all(StorageEntry)
    refute ciphertext =~ "plain-value"
  end

  test "lists keys under a prefix, ordered by their bytes" do
    for key <- ["b", "app/two", "app/one", "Z", "é"], do: set(key, 1)
    set("app/key", 1, %{"secret" => true})

    assert keys() == ["Z", "app/key", "app/one", "app/two", "b", "é"]

    assert {:ok, %{entries: [%{key: "app/key", secret: true} | _]}} =
             call("storage/list", %{"prefix" => "app/"})

    assert keys("app/") == ["app/key", "app/one", "app/two"]
    assert keys("none") == []
  end

  test "deletes a key, set or not" do
    set("app", 1)

    assert call("storage/delete", %{"key" => "app"}) == {:ok, %{}}
    assert call("storage/delete", %{"key" => "app"}) == {:ok, %{}}
    assert get("app") == {:ok, nil}
  end

  test "an Extension sees and changes only its own keys" do
    set("app", "mine")

    assert get("app", @other) == {:ok, nil}
    assert keys("", @other) == []

    set("app", "theirs", %{}, @other)
    call("storage/delete", %{"key" => "app"}, @other)

    assert get("app") == {:ok, %{value: "mine", secret: false}}
  end

  defp refused(errors), do: {:error, -32_602, "Invalid params", %{errors: errors}}

  test "refuses a key that does not fit" do
    longest = String.duplicate("é", 128)

    assert set(longest, 1) == {:ok, %{}}

    for {key, message} <- [
          {"", "can't be blank"},
          {1, "is invalid"},
          {longest <> "a", "should be at most 256 byte(s)"},
          {"nul\u0000", "must not contain U+0000"}
        ] do
      assert set(key, 1) == refused(%{key: [message]})
      assert get(key) == refused(%{key: [message]})
      assert call("storage/delete", %{"key" => key}) == refused(%{key: [message]})
    end
  end

  test "limits the size of a value" do
    largest = String.duplicate("x", 65_534)

    assert set("app", largest) == {:ok, %{}}

    assert set("app", largest <> "x") ==
             refused(%{value: ["should be at most 65536 byte(s)"]})

    assert get("app") == {:ok, %{value: largest, secret: false}}
  end

  test "limits the number of keys, and still replaces one at the limit" do
    rows =
      for number <- 1..1_000 do
        %{
          extension_identifier: @identifier,
          key: "key-#{number}",
          secret: false,
          ciphertext: "unread",
          inserted_at: DateTime.utc_now(),
          updated_at: DateTime.utc_now()
        }
      end

    Repo.insert_all(StorageEntry, rows)

    assert set("one-more", 1) ==
             refused(%{key: ["is one too many: an Extension stores at most 1000 keys"]})

    assert set("key-1", "replaced") == {:ok, %{}}
    assert get("key-1") == {:ok, %{value: "replaced", secret: false}}
    assert set("one-more", 1, %{}, @other) == {:ok, %{}}
  end

  test "a set for an Extension that is no longer registered fails as a timer's does" do
    assert set("app", 1, %{}, "com.example.gone") == {:error, -32_603, "Internal error"}
  end

  test "re-encryption leaves a row that changed or is gone since it was read" do
    set("changed", "old")
    set("gone", "old")
    read = Map.new(Storage.encrypted_values(), fn {entry, _salt} -> {entry.key, entry} end)
    set("changed", "new")
    call("storage/delete", %{"key" => "gone"})

    assert Storage.replace_ciphertext(read["changed"], "stale") == 0
    assert Storage.replace_ciphertext(read["gone"], "stale") == 0
    assert get("changed") == {:ok, %{value: "new", secret: false}}
    assert get("gone") == {:ok, nil}
  end

  test "refuses params that do not fit" do
    assert set("app", 1, %{"secret" => "yes"}) == refused(%{secret: ["is invalid"]})
    assert set("app", 1, %{"secret" => nil}) == refused(%{secret: ["can't be blank"]})
    assert call("storage/set", %{"key" => "app"}) == refused(%{value: ["can't be blank"]})
    assert call("storage/get", %{}) == refused(%{key: ["can't be blank"]})

    for {method, params} <- [
          {"storage/delete", []},
          {"storage/list", %{}},
          {"storage/list", %{"prefix" => 1}}
        ] do
      assert call(method, params) == {:error, -32_602, "Invalid params"}
    end
  end

  test "a failure is answered and logged without the value" do
    log =
      capture_log(fn ->
        assert set("app", {:not_json, "do-not-log"}) == {:error, -32_603, "Internal error"}
      end)

    assert log =~ "storage/set of Extension #{@identifier} failed"
    refute log =~ "do-not-log"
  end

  test "disabling and registering again keep the storage, deleting drops it", %{owner: owner} do
    set("app", 1)
    set("app", 2, %{}, @other)
    extension = fn -> Extensions.get_extension!(owner, @identifier) end

    {:ok, _disabled} = Extensions.set_enabled(owner, extension.(), %{"enabled" => false})
    {:ok, _registered} = Extensions.register(owner, @identifier, @registration)
    assert get("app") == {:ok, %{value: 1, secret: false}}

    {:ok, _deleted} = Extensions.delete_extension(owner, extension.())
    {:ok, _registered} = Extensions.register(owner, @identifier, @registration)
    assert get("app") == {:ok, nil}
    assert get("app", @other) == {:ok, %{value: 2, secret: false}}
  end
end
