#pragma once
#include <cstdint>
#include "categories.h"

struct DraftCommand {
    uint8_t opcode, descendants, flags, definition;
    uint32_t payload;
};
static_assert(sizeof(DraftCommand) == 8);

constexpr bool draft_can_hide(DraftCommand command, uint32_t category) {
    return command.opcode == 4 && command.descendants == 0
        && (command.flags & 3) == 0 && is_clothing(category);
}
