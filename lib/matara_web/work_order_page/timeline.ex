defmodule MataraWeb.WorkOrderPage.Timeline do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.Components.Card

  alias MataraWeb.WorkOrderPage.{
    TimelineAxis,
    TimelineBand,
    TimelinePhoneRow,
    TimelineRow,
    TimelineScale,
    TimelineStrip
  }

  attr :data, :any, required: true

  def timeline(assigns) do
    scale = TimelineScale.build(assigns.data)

    assigns =
      assign(assigns,
        scale: scale,
        bands: Enum.filter(scale.segments, &(&1.kind == :band)),
        rows:
          Enum.map(assigns.data.work_items, &Map.put(&1, :bars, TimelineScale.bars(scale, &1))),
        segments: Jason.encode!(Enum.map(scale.segments, &[&1.kind, &1.from, &1.to, &1.x, &1.w])),
        day: Calendar.strftime(assigns.data.started_at, "%b %-d")
      )

    ~H"""
    <Card.card variant="theme-panel" class="wop-timeline" aria-labelledby="work-order-timeline-label">
      <h2 id="work-order-timeline-label" class="theme-heading">Timeline</h2>
      <div
        id="work-order-timeline"
        class="tl-root"
        phx-hook=".TimelineWindow"
        data-total={@scale.width}
        data-segments={@segments}
        data-origin={DateTime.to_iso8601(@data.started_at)}
        style={"--tl-total:#{@scale.width}"}
      >
        <div class="tl-scroll">
          <div class="tl-body" style={"--tl-width:#{ceil(@scale.width)}px"}>
            <TimelineAxis.axis ticks={@scale.ticks} day={@day} />
            <TimelineRow.row
              :for={item <- @rows}
              href={"/dev/work-orders/#{@data.order_id}?item=#{item.id}"}
              selected={item.id == @data.selected_id}
              title={title(item)}
              station={unless item.root?, do: item.station}
              span={item.bars.span}
              work={item.bars.work}
            />
            <TimelineBand.band
              :for={band <- @bands}
              left={band.x}
              width={band.w}
              duration={TimelineScale.duration(band.from, band.to)}
              reason={band.reason}
            />
          </div>
        </div>
        <div class="tl-phone">
          <div class="tl-phone-head">
            <div class="tl-clock">
              <b data-tl-clock-start></b>
              <span>15 min window</span>
              <b data-tl-clock-end></b>
            </div>
            <TimelineStrip.strip rows={@rows} bands={@bands} />
          </div>
          <div class="tl-phone-list">
            <TimelinePhoneRow.row
              :for={item <- @rows}
              href={"/dev/work-orders/#{@data.order_id}?item=#{item.id}"}
              selected={item.id == @data.selected_id}
              title={title(item)}
              station={unless item.root?, do: item.station}
              span={item.bars.span}
              work={item.bars.work}
            />
            <TimelineBand.band
              :for={band <- @bands}
              left={band.x}
              width={band.w}
              duration={TimelineScale.duration(band.from, band.to)}
              reason={band.reason}
            />
          </div>
        </div>
      </div>
      <script :type={Phoenix.LiveView.ColocatedHook} name=".TimelineWindow">
        const WINDOW = 300
        const PAD = 25
        const MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        const MS_PER_UNIT = 3000

        export default {
          mounted() {
            this.media = window.matchMedia("(max-width: 639px)")
            this.cur = null
            this.target = 0
            this.frame = null
            this.dragging = null
            this.snap = false
            this.listeners = new AbortController()
            const options = {signal: this.listeners.signal}
            const passive = {signal: this.listeners.signal, passive: true}

            window.addEventListener("scroll", () => this.follow(false), passive)
            window.addEventListener("resize", () => this.reset(), options)
            this.media.addEventListener("change", () => this.reset(), options)

            const strip = this.el.querySelector("[data-tl-strip]")
            strip.addEventListener("pointerdown", event => this.pointerDown(event, strip), options)
            strip.addEventListener("pointermove", event => this.pointerMove(event, strip), options)
            const end = () => this.pointerEnd()
            strip.addEventListener("pointerup", end, options)
            strip.addEventListener("pointercancel", end, options)

            this.reset()
          },

          updated() {
            this.reset()
          },

          destroyed() {
            this.listeners.abort()
            cancelAnimationFrame(this.frame)
          },

          phone() {
            return this.media.matches
          },

          reset() {
            this.data = {
              total: Number(this.el.dataset.total),
              segments: JSON.parse(this.el.dataset.segments),
              origin: new Date(this.el.dataset.origin)
            }

            if (!this.phone()) {
              cancelAnimationFrame(this.frame)
              this.frame = null
              this.cur = null
              this.el.style.removeProperty("--tl-w0")
              this.el.querySelectorAll(".tl-phone-row[data-cut]").forEach(row => row.removeAttribute("data-cut"))
              return
            }

            this.placeHead()
            this.follow(true)
          },

          placeHead() {
            const header = document.querySelector(".site-header")
            const top = header ? header.getBoundingClientRect().bottom + 8 : 8
            const head = this.el.querySelector(".tl-phone-head")
            this.el.style.setProperty("--tl-pin-top", `${Math.max(top, 8)}px`)
            this.el.style.setProperty("--tl-head-h", `${head.offsetHeight}px`)
          },

          geometry() {
            const rows = Array.from(this.el.querySelectorAll(".tl-phone-row"))
            const head = this.el.querySelector(".tl-phone-head")
            const scrollY = window.scrollY
            const tops = rows.map(row => row.getBoundingClientRect().top + scrollY)
            let running = 0
            const starts = rows.map(row => (running = Math.max(running, Number(row.dataset.from))))
            const pin = parseFloat(this.el.style.getPropertyValue("--tl-pin-top")) + head.offsetHeight
            const first = tops[0]
            const last = tops[tops.length - 1]
            const maxScroll = document.documentElement.scrollHeight - window.innerHeight
            const maxP = maxScroll + pin
            const scale = maxP < last && maxP > first ? (last - first) / (maxP - first) : 1
            return {rows, tops, starts, pin, first, scale, maxScroll}
          },

          startFor(g) {
            if (g.rows.length === 0) return 0
            const p = window.scrollY + g.pin
            const q = g.first + (p - g.first) * g.scale
            let i = 0
            while (i + 1 < g.rows.length && g.tops[i + 1] <= q) i++
            let start = g.starts[i]
            if (i + 1 < g.rows.length && q > g.tops[i]) {
              const frac = (q - g.tops[i]) / (g.tops[i + 1] - g.tops[i])
              start += (g.starts[i + 1] - g.starts[i]) * frac
            }
            return this.clamp(start - PAD)
          },

          scrollFor(g, window0) {
            const u = window0 + PAD
            let i = 0
            while (i + 1 < g.rows.length && g.starts[i + 1] <= u) i++
            let q = g.tops[i]
            if (i + 1 < g.rows.length && g.starts[i + 1] > g.starts[i] && u > g.starts[i]) {
              const frac = (u - g.starts[i]) / (g.starts[i + 1] - g.starts[i])
              q += (g.tops[i + 1] - g.tops[i]) * frac
            }
            const p = g.first + (q - g.first) / g.scale
            return Math.max(0, Math.min(g.maxScroll, p - g.pin))
          },

          clamp(value) {
            return Math.max(0, Math.min(this.data.total - WINDOW * 0.2, value))
          },

          follow(snap) {
            if (!this.phone()) return
            this.target = this.startFor(this.geometry())
            if (this.cur === null || snap || this.snap) {
              this.cur = this.target
              this.paint()
            } else if (!this.frame) {
              this.last = performance.now()
              this.frame = requestAnimationFrame(now => this.tick(now))
            }
          },

          tick(now) {
            const dt = Math.min(64, now - this.last)
            this.last = now
            this.cur += (this.target - this.cur) * (1 - Math.exp(-dt / 70))
            if (Math.abs(this.target - this.cur) < 0.05) {
              this.cur = this.target
              this.frame = null
            } else {
              this.frame = requestAnimationFrame(next => this.tick(next))
            }
            this.paint()
          },

          paint() {
            const w0 = this.cur
            const w1 = w0 + WINDOW
            this.el.style.setProperty("--tl-w0", w0.toFixed(2))
            this.el.querySelector("[data-tl-clock-start]").textContent = this.clock(w0, "start")
            this.el.querySelector("[data-tl-clock-end]").textContent = this.clock(Math.min(w1, this.data.total), "end")

            this.el.querySelectorAll(".tl-phone-row").forEach(row => {
              const from = Number(row.dataset.from)
              const to = Number(row.dataset.to)
              const cut = []
              if (to < w0) cut.push("off-left")
              else if (from > w1) cut.push("off-right")
              else {
                if (from < w0) cut.push("left")
                if (to > w1) cut.push("right")
              }
              const value = cut.join(" ")
              if ((row.dataset.cut || "") !== value) {
                if (value) row.dataset.cut = value
                else row.removeAttribute("data-cut")
              }
            })
          },

          clock(units, edge) {
            const segment =
              this.data.segments.find(([, , , x, w]) => units <= x + w) ||
              this.data.segments[this.data.segments.length - 1]
            const [kind, from, to, x] = segment
            let ms
            if (kind === "band") ms = edge === "start" ? to : from
            else ms = from + Math.max(0, units - x) * MS_PER_UNIT
            const date = new Date(ms)
            const time = date.toISOString().slice(11, 16)
            const day = date.toISOString().slice(0, 10)
            if (day === this.data.origin.toISOString().slice(0, 10)) return time
            return `${MONTHS[date.getUTCMonth()]} ${date.getUTCDate()} ${time}`
          },

          unitsAt(event, strip) {
            const rect = strip.getBoundingClientRect()
            const fraction = Math.max(0, Math.min(1, (event.clientX - rect.left) / rect.width))
            return fraction * this.data.total
          },

          pointerDown(event, strip) {
            if (!this.phone()) return
            event.preventDefault()
            strip.setPointerCapture(event.pointerId)
            const onBox = event.target.closest("[data-tl-window]") !== null
            const u = this.unitsAt(event, strip)
            this.dragging = {grab: onBox ? u - this.cur : WINDOW / 2, moved: false}
            if (!onBox) {
              const g = this.geometry()
              window.scrollTo({top: this.scrollFor(g, this.clamp(u - WINDOW / 2)), behavior: "smooth"})
            }
          },

          pointerMove(event, strip) {
            if (!this.dragging) return
            const g = this.geometry()
            const u = this.unitsAt(event, strip)
            this.snap = true
            window.scrollTo({top: this.scrollFor(g, this.clamp(u - this.dragging.grab)), behavior: "instant"})
            this.dragging.moved = true
          },

          pointerEnd() {
            this.dragging = null
            this.snap = false
          }
        }
      </script>
    </Card.card>
    """
  end

  defp title(%{root?: true} = item), do: item.station || item.title
  defp title(item), do: item.title
end
