defmodule Matara.Work.Projections.Blockers do
  @moduledoc false

  alias EventSourcing.Projection
  alias Matara.Work.Codec
  alias Matara.Work.Partition
  alias Matara.Work.Views.Blocker

  def projection do
    %Projection{
      name: "blockers",
      partition: Partition.name(),
      decode: &Codec.decode/1,
      project: &Blocker.project/2
    }
  end
end
