// The desktop migration can land after a web client has already shipped.
export async function withPlayerAgeExceptionColumn(read) {
  try {
    return await read(true);
  } catch (error) {
    if (
      !['42703', 'PGRST204'].includes(error?.code) ||
      !/\bage_exception\b/i.test(error?.message ?? '')
    )
      throw error;
    return read(false);
  }
}
