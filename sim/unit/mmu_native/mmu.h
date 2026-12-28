#ifndef MMU_NATIVE_H
#define MMU_NATIVE_H

#include <cstdint>

// =============================================================================
// MMU Register Addresses (Z80 IO Ports)
// =============================================================================

namespace MMURegisterAddress {
    // Основные регистры управления
    constexpr uint16_t MMIO_PAGE      = 0x00EA; // v4a: MMIO page of the supervisor (EAh)
    constexpr uint16_t MMIO_PAGE_USER = 0x00FA; // v4a: MMIO page of the user (FAh)
    constexpr uint16_t EXIT_STATUS    = 0x00F1; // v4a: write arms the exit, read = status
    constexpr uint16_t VERSION        = 0x00E7; // v4a: MMU_VERSION (04h)
    constexpr uint16_t STUB_E8        = 0x00E8; // v4a: E8h-E9h/F8h-F9h read 00h (v4b counters)
    constexpr uint16_t SYSCALL        = 0x00F2; // SysCall регистр (триггер)
    constexpr uint16_t CONTROL        = 0x00F0; // Регистр управления
    // Mapper v3: two mirror-symmetric sets (A4 picks the set)
    constexpr uint16_t SUPER_SLOT     = 0x00EB; // SLOT_SUPER
    constexpr uint16_t USER_SLOT      = 0x00FB; // SLOT_USER
    constexpr uint16_t SUPER_BANK_0   = 0x00EC; // SUPER_MAPPER_0..3: ECh-EFh
    constexpr uint16_t BANK_0         = 0x00FC; // USER_MAPPER_0..3: FCh-FFh
    constexpr uint16_t BANK_1         = 0x00FD;
    constexpr uint16_t BANK_2         = 0x00FE;
    constexpr uint16_t BANK_3         = 0x00FF;
    constexpr uint16_t GATE_LO        = 0x00E2; // GATE (16 bits), v4a (v3: E8h-E9h)
    constexpr uint16_t GATE_HI        = 0x00E3;
    constexpr uint16_t FREE_E0        = 0x00E0; // E0h-E1h, E4h-E6h: free (read FFh)

    // Legacy SysCall (для обратной совместимости)
    constexpr uint16_t SYSCALL_LEGACY = 0xF200; // Legacy SysCall порт
};

// =============================================================================
// Control Register Bits
// =============================================================================

namespace ControlRegister {
    // Functional bits
    constexpr uint8_t NATIVE_MODE        = 0b00000010; // Bit 1 (RTL actual): 1=nativo, 0=legacy
    constexpr uint8_t SUPERVISOR_MODE    = 0b00000001; // Bit 0 (RTL actual): escribir 0 = salir de supervisor
    constexpr uint8_t SUPERVISOR_HOOK    = 0b00000100; // Бит 2: 1=Включить аппаратный захват
    
    // Reserved bit
    constexpr uint8_t RESERVED_3         = 0b00001000; // Бит 3: Зарезервировано
    
    // Security bits
    constexpr uint8_t MMIO_USERLOCK      = 0b00010000; // Бит 4: 1=Блокировать доступ к MMIO в user mode
    
    // Reserved bits
    constexpr uint8_t RST20_TRAP         = 0b00100000; // Bit 5 (v4c): RST 20h from the user traps (1 after reset)
    constexpr uint8_t RESERVED_6         = 0b01000000; // Бит 6: Зарезервировано
    constexpr uint8_t RESERVED_7         = 0b10000000; // Бит 7: Зарезервировано
    
    // Default value после сброса
    constexpr uint8_t DEFAULT            = 0b00010011; // native=1, supervisor=1, mmio_lock=1
    
    // Useful masks
    constexpr uint8_t FUNCTIONAL_MASK    = 0b00000111; // Маска функциональных битов
    constexpr uint8_t SECURITY_MASK      = 0b00010000; // Маска битов безопасности
};

// =============================================================================
// Wishbone Address Ranges
// =============================================================================

namespace WishboneAreas {
    constexpr uint32_t MMIO_BASE      = 0xFF0000;   // Базовый адрес MMIO
    constexpr uint32_t MMIO_END       = 0xFFFFFF;   // Конец MMIO области
    
    // Legacy MMIO (для эмуляции CPC)
    constexpr uint32_t LEGACY_MMIO_BASE = 0xFF4000; // Legacy устройства
    constexpr uint32_t LEGACY_MMIO_END  = 0xFFFFFF;
    
    // Современные устройства Aleste LX
    constexpr uint32_t MODERN_MMIO_BASE = 0xFF0000; // Современные устройства
    constexpr uint32_t MODERN_MMIO_END  = 0xFF3FFF;
};

// =============================================================================
// Helper Functions
// =============================================================================

namespace mmu_utils {
    
    // Проверка битов управления
    inline bool is_native_mode(uint8_t control_reg) {
        return control_reg & ControlRegister::NATIVE_MODE;
    }
    
    inline bool is_supervisor_mode(uint8_t control_reg) {
        return control_reg & ControlRegister::SUPERVISOR_MODE;
    }
    
    inline bool is_mmio_locked(uint8_t control_reg) {
        return control_reg & ControlRegister::MMIO_USERLOCK;
    }
    
    inline bool is_supervisor_hook_enabled(uint8_t control_reg) {
        return control_reg & ControlRegister::SUPERVISOR_HOOK;
    }
    
    // Вычисление физического адреса
    inline uint32_t calculate_physical_address(uint8_t slot, uint8_t bank, uint16_t offset) {
        // Формат: {slot[1:0], bank[7:0], offset[13:0]}
        return ((slot & 0x03) << 22) | ((bank & 0xFF) << 14) | (offset & 0x3FFF);
    }
    
    // Проверка, является ли порт регистром MMU
    inline bool is_mmu_register_port(uint16_t port) {
        return (port >= 0x00D0 && port <= 0x00EF);
    }
    
    // Проверка, заблокирован ли доступ к порту
    inline bool is_port_locked(bool supervisor_mode, bool mmio_userlock, uint16_t port) {
        // В supervisor mode всё разрешено
        if (supervisor_mode) return false;
        
        // В user mode проверяем mmio_userlock
        if (mmio_userlock) {
            // При mmio_userlock=1 блокируем:
            // - порты 00-BF (MMIO окно)
            // - порты D3, D7, D9, DB-DF (регистры MMU)
            if (port <= 0x00BF) return true;
            if (port == 0x00D3 || port == 0x00D7 || port == 0x00D9 || port == 0x00DB) return true;
            if (port >= 0x00DC && port <= 0x00DF) return true;
        }
        
        return false;
    }
}

#endif // MMU_NATIVE_H