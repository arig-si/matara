import { clsx, type ClassValue } from 'clsx'
import { extendTailwindMerge } from 'tailwind-merge'
import { gapClasses } from './spacing'

const twMerge = extendTailwindMerge({
  extend: { theme: { text: ['body', 'caption', 'title', 'heading'], spacing: Object.keys(gapClasses) } },
})

export function cn(...inputs: ClassValue[]) {
  return twMerge(clsx(inputs))
}

/** Like Omit, but keeps the known keys of types that also have an index signature. */
export type Without<T, K extends PropertyKey> = { [P in keyof T as P extends K ? never : P]: T[P] }
