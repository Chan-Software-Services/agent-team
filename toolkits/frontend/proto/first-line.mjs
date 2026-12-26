// An error as one line, for a refusal, a payload's `absent` entry or a note.
//
//   firstLine(error)   the first line of its message, else of the value itself, without the
//                      "<object>.<method>: " Playwright puts before it
export const firstLine = (error) => String(error?.message ?? error).split("\n")[0].replace(/^\w+\.\w+: /, "");
