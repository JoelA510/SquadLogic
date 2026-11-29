import { invoke } from '@tauri-apps/api/core';

/** Invoke a registered local command. The native store checks the window and active session. */
export async function invokeDesktop(command, args = {}) {
  try {
    return await invoke(command, args);
  } catch (error) {
    if (typeof error === 'string') throw new Error(error);
    throw error;
  }
}
