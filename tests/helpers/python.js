// The Windows Python installer exposes python.exe. Linux uses the versioned executable.
export const python = process.env.PYTHON || (process.platform === 'win32' ? 'python' : 'python3');
