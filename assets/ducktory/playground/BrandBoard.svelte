<script lang="ts">
  import { AppIcon, BrandPanel, DuckIcon, DuckLoader, Logo, Wordmark, type DuckMood } from '../design-system'
  import Panel from './Panel.svelte'

  const moods: DuckMood[] = [
    'default',
    'wink',
    'sleepy',
    'happy',
    'grumpy',
    'unimpressed',
    'bored',
    'mischievous',
    'dizzy',
    'smitten',
    'starstruck',
    'cool',
    'pirate',
    'festive',
  ]

  const colors = [
    { name: 'Ink Black', hex: '#111111', className: 'bg-ink' },
    { name: 'Warm Off-White', hex: '#F8F5EE', className: 'bg-paper border-2 border-sand-300' },
    { name: 'Duck Orange (Accent)', hex: '#FF8A00', className: 'bg-duck' },
  ]
</script>

<div class="grid gap-4 lg:grid-cols-6">
  <Panel class="grid place-items-center py-14 lg:col-span-6">
    <Logo class="text-[clamp(2.5rem,7vw,6rem)]" />
  </Panel>

  <Panel label="Icon (primary)" class="lg:col-span-2">
    <div class="grid h-full place-items-center py-6"><DuckIcon class="w-40" title="Ducktory duck" /></div>
  </Panel>
  <Panel label="Wordmark (primary)" class="lg:col-span-2">
    <div class="grid h-full place-items-center py-6"><Wordmark class="text-[3.25rem]" /></div>
  </Panel>
  <Panel label="Lockup (primary)" class="lg:col-span-2">
    <div class="grid h-full place-items-center py-4"><Logo layout="stacked" class="text-[2.5rem]" /></div>
  </Panel>

  <Panel label="Brand panel" class="lg:col-span-6">
    <BrandPanel tagline="Coordinate work across agents." />
  </Panel>

  <Panel label="Icon variations" class="lg:col-span-4">
    <div class="grid grid-cols-[repeat(auto-fill,minmax(7.5rem,1fr))] gap-y-4 py-2">
      {#each moods as mood (mood)}
        <figure class="flex flex-col items-center gap-3 pt-6">
          <DuckIcon {mood} class="w-20" />
          <figcaption class="text-xs font-semibold tracking-[0.16em] uppercase">{mood}</figcaption>
        </figure>
      {/each}
    </div>
  </Panel>
  <Panel label="Color" class="lg:col-span-2">
    <ul class="flex flex-col gap-4 py-2">
      {#each colors as color (color.hex)}
        <li class="flex items-center gap-4">
          <span class="size-11 rounded-full {color.className}"></span>
          <span class="flex flex-col leading-tight">
            <span class="font-semibold">{color.name}</span>
            <span class="font-mono text-sm text-muted-foreground">{color.hex}</span>
          </span>
        </li>
      {/each}
    </ul>
  </Panel>

  <Panel label="App icon" class="lg:col-span-2">
    <div class="flex h-full flex-wrap items-center justify-center gap-6 py-4">
      <figure class="flex flex-col items-center gap-3">
        <AppIcon class="size-28" />
        <figcaption class="text-xs font-semibold tracking-[0.16em] uppercase">Light</figcaption>
      </figure>
      <figure class="flex flex-col items-center gap-3">
        <AppIcon tone="dark" class="size-28" />
        <figcaption class="text-xs font-semibold tracking-[0.16em] uppercase">Dark</figcaption>
      </figure>
    </div>
  </Panel>

  <Panel label="Loader" class="lg:col-span-4">
    <div class="flex flex-wrap items-end justify-center gap-8 py-4">
      <figure class="flex flex-col items-center gap-3">
        <DuckLoader size={128} />
        <figcaption class="text-xs font-semibold tracking-[0.16em] uppercase">128px</figcaption>
      </figure>
      <figure class="flex flex-col items-center gap-3">
        <DuckLoader />
        <figcaption class="text-xs font-semibold tracking-[0.16em] uppercase">64px</figcaption>
      </figure>
    </div>
  </Panel>

  <Panel label="Type" class="lg:col-span-6">
    <div class="grid items-center gap-6 py-4 md:grid-cols-[1fr_auto_1fr]">
      <div class="flex justify-center"><Wordmark class="text-[3.5rem]" /></div>
      <div class="hidden h-16 w-px bg-sand-400 md:block"></div>
      <div>
        <p class="font-display text-xl font-bold">Outfit, from Black to Regular</p>
        <p class="text-muted-foreground">Bold, rounded and friendly. Black for the wordmark and display, Bold for headings, Regular for everything else.</p>
      </div>
    </div>
  </Panel>
</div>
