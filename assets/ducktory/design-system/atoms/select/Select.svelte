<script lang="ts" module>
  export type SelectOption = string | { value: string; label: string; disabled?: boolean }
</script>

<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import {
    Select as Base,
    SelectContent,
    SelectItem,
    SelectItemIndicator,
    SelectTrigger,
    SelectValue,
  } from '@ui-sdk/svelte/select'
  import { CheckIcon, ChevronDownIcon } from '@lucide/svelte'
  import { cn, type Without } from '../../utils'

  type Props = Without<ComponentProps<typeof Base>, 'items' | 'children'> & {
    items: SelectOption[]
    /** Classes for the trigger, the part you see on the page. */
    class?: string
  }

  let { items, value = $bindable(), class: className, ...rest }: Props = $props()

  const options = $derived(items.map((item) => (typeof item === 'string' ? { value: item, label: item } : item)))
</script>

<Base items={options} bind:value {...rest}>
  <SelectTrigger
    class={cn(
      'inline-flex h-10 w-full min-w-40 cursor-pointer items-center justify-between gap-2 rounded-md border-2 border-input bg-popover px-3 text-left text-[0.9375rem]',
      'transition-[border-color,box-shadow] hover:border-sand-700 data-open:border-ink',
      'focus-visible:border-ink focus-visible:ring-4 focus-visible:ring-duck-200 focus-visible:outline-none',
      'data-disabled:cursor-not-allowed data-disabled:opacity-50 data-invalid:border-destructive',
      className,
    )}
  >
    <SelectValue class="truncate data-placeholder:text-sand-550" />
    <ChevronDownIcon class="size-4 shrink-0 opacity-70" />
  </SelectTrigger>
  <SelectContent
    class={cn(
      'z-50 max-h-(--available-height) min-w-(--anchor-width) overflow-y-auto rounded-lg border-2 border-ink bg-popover p-1 text-popover-foreground shadow-lg',
      'origin-(--transform-origin) transition-[opacity,scale] duration-150',
      'data-starting-style:scale-95 data-starting-style:opacity-0 data-ending-style:scale-95 data-ending-style:opacity-0 motion-reduce:transition-none',
    )}
  >
    {#each options as option (option.value)}
      <SelectItem
        value={option.value}
        disabled={option.disabled}
        class="relative flex cursor-pointer items-center justify-between gap-6 rounded-md py-2 pr-2 pl-3 text-[0.9375rem] outline-none select-none data-disabled:cursor-not-allowed data-disabled:opacity-40 data-highlighted:bg-brand-soft data-selected:font-semibold"
      >
        {option.label}
        <SelectItemIndicator class="text-brand-strong">
          <CheckIcon class="size-4" strokeWidth={3} />
        </SelectItemIndicator>
      </SelectItem>
    {/each}
  </SelectContent>
</Base>
