<script lang="ts">
  import { PasswordInput, PasswordInputControl, PasswordInputToggle } from '@ui-sdk/svelte/password-input'
  import { EyeIcon, EyeOffIcon } from '@lucide/svelte'
  import { cn } from '../../utils'

  interface Props {
    value?: string
    name?: string
    autocomplete?: 'current-password' | 'new-password'
    required?: boolean
    invalid?: boolean
    class?: string
    onValueChange?: (value: string) => void
    onblur?: () => void
  }

  let {
    value = $bindable(''),
    name,
    autocomplete = 'current-password',
    required,
    invalid = false,
    class: className,
    onValueChange,
    onblur,
  }: Props = $props()

  let visible = $state(false)
</script>

<PasswordInput bind:value bind:visible {name} {required} autoComplete={autocomplete} {onValueChange} class={cn('relative flex w-full items-center', className)}>
  <PasswordInputControl
    {onblur}
    aria-invalid={invalid ? 'true' : undefined}
    spellcheck="false"
    class="h-10 w-full min-w-0 rounded-md border-2 border-input bg-popover pr-11 pl-3 text-[0.9375rem] text-foreground outline-none hover:border-sand-700 focus-visible:border-ink focus-visible:ring-4 focus-visible:ring-duck-200 aria-invalid:border-destructive data-invalid:border-destructive"
  />
  <PasswordInputToggle
    aria-label="Show password"
    class="absolute right-1 grid size-8 cursor-pointer place-items-center rounded-md text-muted-foreground hover:bg-accent hover:text-foreground focus-visible:outline-2 focus-visible:outline-ring"
  >
    {#if visible}<EyeOffIcon class="size-4" aria-hidden="true" />{:else}<EyeIcon class="size-4" aria-hidden="true" />{/if}
  </PasswordInputToggle>
</PasswordInput>
