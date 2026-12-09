import src.types;
namespace puffin;

// The decoder's state: the text, the position, whether anything went wrong and how deep it is.
struct JsonReader { text: const u8[:], pos: i64 = 0, err: bool = false, depth: i64 = 0 }
