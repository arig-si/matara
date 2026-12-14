<script lang="ts" module>
  import type { HTMLAnchorAttributes } from 'svelte/elements'

  export interface LinkMenuItem {
    id: string
    link: HTMLAnchorAttributes & Record<`data-${string}`, string>
    current?: boolean
  }
</script>

<script lang="ts" generics="Item extends LinkMenuItem">
  import type { Snippet } from 'svelte'
  import { ChevronDownIcon } from '@lucide/svelte'
  import { Menu, MenuContent, MenuItem, MenuTrigger } from '../../molecules/menu'

  interface Props {
    label: string
    items: Item[]
    item: Snippet<[Item]>
    more?: { label: string; onSelect: () => void }
  }

  let { label, items, item, more }: Props = $props()
</script>

<Menu>
  <MenuTrigger variant="outline" size="sm">{label} <ChevronDownIcon aria-hidden="true" /></MenuTrigger>
  <MenuContent class="max-h-80 min-w-32 overflow-y-auto">
    {#each items as entry (entry.id)}
      <MenuItem value={entry.id} current={entry.current} class="whitespace-nowrap">
        {#snippet render({ props })}
          <a {...entry.link} {...props}>{@render item(entry)}</a>
        {/snippet}
      </MenuItem>
    {/each}
    {#if more}
      <MenuItem value="more" closeOnSelect={false} looksLikeLink onSelect={more.onSelect}>
        {more.label}
      </MenuItem>
    {/if}
  </MenuContent>
</Menu>
