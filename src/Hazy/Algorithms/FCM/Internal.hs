module Hazy.Algorithms.FCM.Internal (
    FCMConfig (..),
    FCMError (..),
    Problem,
    validate,
    iterateFCM,
) where

import Control.Monad (when)
import Data.Vector (Vector)
import Data.Vector qualified as V
import Hazy.Core.Types (Degree)

data FCMConfig = FCMConfig
    { fcmClusters :: Int
    , fcmFuzziness :: Double
    , fcmEpsilon :: Double
    , fcmMaxIter :: Int
    }
    deriving (Show, Eq)

-- | Why 'Hazy.Algorithms.FCM.fcm' refused its input.
data FCMError
    = NoPoints
    | -- | The first point has no coordinates.
      EmptyPoints
    | -- | Point index, expected coordinate count (the first point's), actual count.
      RaggedPoint Int Int Int
    | -- | Index of a point holding NaN or an infinity.
      NonFiniteCoordinate Int
    | ClustersNotPositive Int
    | -- | Requested clusters, then the number of points.
      MoreClustersThanPoints Int Int
    | -- | Fuzziness must be finite and greater than 1.
      FuzzinessOutOfRange Double
    | EpsilonNotPositive Double
    | MaxIterNotPositive Int
    deriving (Show, Eq)

{- | Input that passed 'validate': at least one point, every point with the
same nonzero coordinate count, at most that many clusters, and finite
coordinates scaled by a power of two into [-1, 1].
-}
data Problem = Problem
    { problemPoints :: Vector (Vector Double)
    , problemExponent :: Int
    , problemDims :: Int
    , problemClusters :: Int
    , problemFuzziness :: Double
    , problemEpsilon :: Double
    , problemMaxIter :: Int
    }

validate :: FCMConfig -> Vector (Vector Double) -> Either FCMError Problem
validate cfg xs = do
    checkConfig cfg
    dims <- checkPoints xs
    let c = fcmClusters cfg
        n = V.length xs
    when (c > n) (Left (MoreClustersThanPoints c n))
    -- Scaling keeps squared distances and weighted sums from overflowing on
    -- large finite inputs; a power of two keeps the scaling exact.
    let k = exponent (V.maximum (V.map (V.maximum . V.map abs) xs))
    pure
        Problem
            { problemPoints = V.map (V.map (scaleFloat (negate k))) xs
            , problemExponent = k
            , problemDims = dims
            , problemClusters = c
            , problemFuzziness = fcmFuzziness cfg
            , problemEpsilon = fcmEpsilon cfg
            , problemMaxIter = fcmMaxIter cfg
            }

checkConfig :: FCMConfig -> Either FCMError ()
checkConfig cfg
    | c < 1 = Left (ClustersNotPositive c)
    | not (m > 1 && not (isInfinite m)) = Left (FuzzinessOutOfRange m)
    | not (eps > 0) = Left (EpsilonNotPositive eps)
    | maxIter < 1 = Left (MaxIterNotPositive maxIter)
    | otherwise = Right ()
  where
    c = fcmClusters cfg
    m = fcmFuzziness cfg
    eps = fcmEpsilon cfg
    maxIter = fcmMaxIter cfg

-- | The shared coordinate count.
checkPoints :: Vector (Vector Double) -> Either FCMError Int
checkPoints xs = case xs V.!? 0 of
    Nothing -> Left NoPoints
    Just p0
        | V.null p0 -> Left EmptyPoints
        | otherwise -> V.length p0 <$ V.imapM_ (checkPoint (V.length p0)) xs

checkPoint :: Int -> Int -> Vector Double -> Either FCMError ()
checkPoint dims i p
    | V.length p /= dims = Left (RaggedPoint i dims (V.length p))
    | V.any (\x -> isNaN x || isInfinite x) p = Left (NonFiniteCoordinate i)
    | otherwise = Right ()

initMembership :: Int -> Int -> Vector (Vector Degree)
initMembership n c = V.generate n $ \i ->
    let raw = V.generate c $ \j ->
            1.0 + 0.1 * sin (fromIntegral (i * 7 + j * 13))
        s = V.sum raw
     in V.map (/ s) raw

meanPoint :: Problem -> Vector Double
meanPoint p = V.generate (problemDims p) $ \d ->
    V.sum (V.map (`V.unsafeIndex` d) xs) / fromIntegral (V.length xs)
  where
    xs = problemPoints p

-- | A cluster no point belongs to keeps its previous center.
updateCenters :: Problem -> Vector (Vector Double) -> Vector (Vector Degree) -> Vector (Vector Double)
updateCenters p previous u = V.imap center previous
  where
    xs = problemPoints p
    center i prev
        | peak == 0 = prev
        | otherwise = V.generate (problemDims p) $ \d ->
            V.sum (V.zipWith (\w x -> w * (x `V.unsafeIndex` d)) weights xs) / V.sum weights
      where
        column = V.map (`V.unsafeIndex` i) u
        peak = V.maximum column
        -- Dividing by the peak keeps the largest weight at 1, so a large
        -- fuzziness cannot underflow every weight to zero.
        weights = V.map (\uj -> (uj / peak) ** problemFuzziness p) column

updateMembership :: Problem -> Vector (Vector Double) -> Vector (Vector Degree)
updateMembership p centers = V.map pointMembership (problemPoints p)
  where
    exp' = 2.0 / (problemFuzziness p - 1.0)
    c = V.length centers

    pointMembership x =
        let dists = V.map (distance x) centers
            onCenter = V.length (V.filter (== 0) dists)
            share = 1.0 / fromIntegral onCenter
         in if onCenter > 0
                then V.map (\d -> if d == 0 then share else 0.0) dists
                else V.generate c $ \i ->
                    let di = dists `V.unsafeIndex` i
                     in 1.0 / V.sum (V.map (\dk -> (di / dk) ** exp') dists)

distance :: Vector Double -> Vector Double -> Double
distance a b = sqrt $ V.sum $ V.zipWith (\x y -> (x - y) ** 2) a b

converged :: Double -> Vector (Vector Degree) -> Vector (Vector Degree) -> Bool
converged eps old new' = maxDiff < eps
  where
    maxDiff = V.maximum $ V.zipWith (\r1 r2 -> V.maximum $ V.zipWith (\a b -> abs (a - b)) r1 r2) old new'

-- | Centers in the caller's coordinates, memberships, and iterations run.
iterateFCM :: Problem -> (Vector (Vector Double), Vector (Vector Degree), Int)
iterateFCM p = go 0 start (initMembership (V.length (problemPoints p)) (problemClusters p))
  where
    start = V.replicate (problemClusters p) (meanPoint p)
    go iter previous u
        | iter >= problemMaxIter p = finish centers u iter
        | converged (problemEpsilon p) u u' = finish centers u' (iter + 1)
        | otherwise = go (iter + 1) centers u'
      where
        centers = updateCenters p previous u
        u' = updateMembership p centers
    finish centers u iter =
        (V.map (V.map (scaleFloat (problemExponent p))) centers, u, iter)
