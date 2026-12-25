//! Windows implementations of the library operations used by this dialect.
pub mod io {
    pub use std::io::*;
    pub fn read(fd: u32, dst: &mut [u8]) -> Result<usize> {
        match fd {
            0 => stdin().lock().read(dst),
            _ => Err(ErrorKind::InvalidInput.into()),
        }
    }
    pub fn write(fd: u32, src: &[u8]) -> Result<usize> {
        let n = match fd {
            1 => stdout().lock().write(src)?,
            2 => stderr().lock().write(src)?,
            _ => return Err(ErrorKind::InvalidInput.into()),
        };
        if n == 0 && !src.is_empty() {
            return Err(ErrorKind::WriteZero.into());
        }
        Ok(n)
    }
}

pub mod env {
    pub struct Args {
        values: Vec<String>,
        next: usize,
    }
    pub fn args() -> Args {
        Args {
            values: std::env::args().collect(),
            next: 0,
        }
    }
    impl Args {
        pub fn next_bytes(&mut self) -> Option<&[u8]> {
            let item = self.values.get(self.next)?;
            self.next += 1;
            Some(item.as_bytes())
        }
    }
    impl Iterator for Args {
        type Item = String;
        fn next(&mut self) -> Option<String> {
            let item = self.values.get(self.next)?;
            self.next += 1;
            Some(item.clone())
        }
    }
}

pub mod slice {
    #[inline(always)]
    pub fn chunk_at_mut<T, const N: usize>(s: &mut [T], start: usize) -> &mut [T; N] {
        s[start..].first_chunk_mut().unwrap()
    }
}

pub mod vec {
    pub trait Zeroable: Default + Copy {}
    impl Zeroable for u8 {}
    impl Zeroable for u16 {}
    impl Zeroable for u32 {}
    impl Zeroable for u64 {}
    impl Zeroable for usize {}

    pub trait ZeroVec {
        fn zeroed(n: usize) -> Self;
        fn extend_zeroed(&mut self, n: usize);
    }
    impl<T: Zeroable> ZeroVec for Vec<T> {
        fn zeroed(n: usize) -> Self {
            vec![T::default(); n]
        }
        fn extend_zeroed(&mut self, n: usize) {
            self.resize(self.len().checked_add(n).unwrap(), T::default());
        }
    }
}

// Fixed-width vectors. LLVM may combine the per-lane operations on ARM64.
// Rattle masks always return u64, including a mask of 32 set bits.
#[allow(non_camel_case_types)]
pub mod simd {
    pub mod prelude {
        pub use super::*;
    }
    #[derive(Copy, Clone)]
    pub struct Lanes<T, const N: usize>([T; N]);
    pub type u8x16 = Lanes<u8, 16>;
    pub type u8x32 = Lanes<u8, 32>;
    pub type u16x8 = Lanes<u16, 8>;
    pub type u32x8 = Lanes<u32, 8>;
    pub type u16x32 = Lanes<u16, 32>;
    pub type i16x32 = Lanes<i16, 32>;
    pub type u64x4 = Lanes<u64, 4>;
    impl<T: Copy, const N: usize> Lanes<T, N> {
        pub fn from_slice(src: &[T]) -> Self {
            Self(*src.first_chunk().unwrap())
        }
        pub fn from_array(a: [T; N]) -> Self {
            Self(a)
        }
        pub fn to_array(self) -> [T; N] {
            self.0
        }
        pub fn splat(value: T) -> Self {
            Self([value; N])
        }
    }
    pub trait Cast {
        fn from_word(x: u16) -> Self;
    }
    impl Cast for u32 {
        fn from_word(x: u16) -> Self {
            x.into()
        }
    }
    impl Cast for i16 {
        fn from_word(x: u16) -> Self {
            x as i16
        }
    }
    impl<const N: usize> Lanes<u16, N> {
        pub fn cast<T: Cast>(self) -> Lanes<T, N> {
            Lanes(self.0.map(T::from_word))
        }
    }
    pub trait ToBytes {
        fn from_le_bytes(src: u8x16) -> Self;
    }
    impl ToBytes for u16x8 {
        fn from_le_bytes(src: u8x16) -> Self {
            Self(std::array::from_fn(|i| {
                u16::from_le_bytes([src.0[i * 2], src.0[i * 2 + 1]])
            }))
        }
    }
    pub struct Mask(u64);
    impl Mask {
        pub fn to_bitmask(self) -> u64 {
            self.0
        }
    }
    pub trait SimdPartialEq {
        fn simd_eq(self, other: Self) -> Mask;
        fn simd_lt(self, other: Self) -> Mask;
    }
    impl<T: Ord, const N: usize> SimdPartialEq for Lanes<T, N> {
        fn simd_eq(self, rhs: Self) -> Mask {
            Mask((0..N).fold(0, |m, i| m | (((self.0[i] == rhs.0[i]) as u64) << i)))
        }
        fn simd_lt(self, rhs: Self) -> Mask {
            Mask((0..N).fold(0, |m, i| m | (((self.0[i] < rhs.0[i]) as u64) << i)))
        }
    }
    macro_rules! binary {
        ($trait:ident, $op:ident) => {
            impl<T: Copy + std::ops::$trait<Output = T>, const N: usize> std::ops::$trait
                for Lanes<T, N>
            {
                type Output = Self;
                fn $op(self, rhs: Self) -> Self {
                    Self(std::array::from_fn(|i| self.0[i].$op(rhs.0[i])))
                }
            }
        };
    }
    binary!(Add, add);
    binary!(BitAnd, bitand);
    binary!(BitXor, bitxor);
    impl std::ops::Shl<u32> for u32x8 {
        type Output = Self;
        fn shl(self, n: u32) -> Self {
            Self(self.0.map(|x| x << n))
        }
    }
    impl std::ops::Shr<u32> for u32x8 {
        type Output = Self;
        fn shr(self, n: u32) -> Self {
            Self(self.0.map(|x| x >> n))
        }
    }
}
