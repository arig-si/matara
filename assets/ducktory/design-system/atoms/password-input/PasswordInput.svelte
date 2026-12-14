<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { PasswordInput as Base, PasswordInputControl, PasswordInputToggle } from '@ui-sdk/svelte/password-input'
  import { EyeIcon, EyeOffIcon } from '@lucide/svelte'
  import { cn } from '../../utils'
  import { buttonVariants } from '../button/variants'
  import { inputClasses } from '../input/classes'

  type Props = Pick<ComponentProps<typeof Base>, 'name' | 'required' | 'onValueChange'> & {
    value?: string
    autocomplete: 'current-password' | 'new-password'
    invalid?: boolean
  }

  let { value = $bindable(''), name, autocomplete, required, invalid = false, onValueChange }: Props = $props()

  let visible = $state(false)
</script>

<Base bind:value bind:visible {name} {required} autoComplete={autocomplete} {onValueChange} class="relative flex w-full items-center">
  <PasswordInputControl aria-invalid={invalid ? 'true' : undefined} spellcheck="false" class={cn(inputClasses, 'pr-11')} />
  <PasswordInputToggle aria-label="Show password" class={buttonVariants({ variant: 'ghost', size: 'icon-sm', class: 'absolute right-1 text-muted-foreground' })}>
    {#if visible}<EyeOffIcon aria-hidden="true" />{:else}<EyeIcon aria-hidden="true" />{/if}
  </PasswordInputToggle>
</Base>
