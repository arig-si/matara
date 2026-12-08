defmodule MataraWeb.Components.Molecules.ExpandableMarkdown do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.Components.Atoms.Markdown

  attr :id, :string, required: true
  attr :text, :string, required: true
  attr :more, :string, required: true
  attr :less, :string, required: true
  attr :cut, :string, values: ["short", "generous"], default: "short"

  def expandable_markdown(assigns) do
    ~H"""
    <div
      id={"#{@id}-expandable"}
      class="expandable-markdown"
      data-cut-size={@cut}
      phx-hook=".Expandable"
    >
      <script :type={Phoenix.LiveView.ColocatedHook} name=".Expandable">
        export default {
          mounted() {
            this.open = false
            this.width = null
            this.prose = this.el.querySelector("[data-expandable-body]")
            this.toggle = this.el.querySelector("[data-expandable-toggle]")
            this.toggle.addEventListener("click", () => {
              this.open = !this.open
              this.apply()
            })
            this.observer = new ResizeObserver(() => {
              const width = this.el.clientWidth
              if (width !== this.width) this.measure()
            })
            this.observer.observe(this.el)
            this.measure()
          },
          updated() {
            this.measure()
          },
          destroyed() {
            this.observer.disconnect()
          },
          measure() {
            this.width = this.el.clientWidth
            this.el.removeAttribute("data-cut")
            const limit = this.el.dataset.cutSize === "generous"
              ? window.innerHeight * 2
              : parseFloat(getComputedStyle(this.prose).fontSize) * 15
            this.prose.style.setProperty("--cut-limit", `${limit}px`)
            this.cut = this.prose.scrollHeight > limit + 1
            this.apply()
          },
          apply() {
            this.el.toggleAttribute("data-cut", this.cut)
            this.el.toggleAttribute("data-open", this.cut && this.open)
            this.toggle.hidden = !this.cut
            this.toggle.setAttribute("aria-expanded", String(this.cut && this.open))
          }
        }
      </script>
      <Markdown.markdown id={@id} text={@text} data-expandable-body />
      <button
        type="button"
        class="expandable-markdown-toggle theme-link"
        aria-expanded="false"
        aria-controls={@id}
        data-expandable-toggle
        hidden
      >
        <span class="expandable-markdown-toggle-more">{@more}</span>
        <span class="expandable-markdown-toggle-less">{@less}</span>
      </button>
    </div>
    """
  end
end
