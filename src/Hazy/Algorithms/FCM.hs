module Hazy.Algorithms.FCM (
    FCMConfig (..),
    FCMError (..),
    FCMResult (..),
    fcm,
    defaultConfig,
) where

import Data.Vector (Vector)
import Hazy.Algorithms.FCM.Internal (FCMConfig (..), FCMError (..), iterateFCM, validate)
import Hazy.Core.Types (Degree)

data FCMResult = FCMResult
    { fcmCenters :: Vector (Vector Double)
    , fcmMembership :: Vector (Vector Degree)
    , fcmIterations :: Int
    }
    deriving (Show)

defaultConfig :: Int -> FCMConfig
defaultConfig c =
    FCMConfig
        { fcmClusters = c
        , fcmFuzziness = 2.0
        , fcmEpsilon = 1e-5
        , fcmMaxIter = 100
        }

fcm :: FCMConfig -> Vector (Vector Double) -> Either FCMError FCMResult
fcm cfg xs = toResult . iterateFCM <$> validate cfg xs
  where
    toResult (centers, membership, iters) =
        FCMResult
            { fcmCenters = centers
            , fcmMembership = membership
            , fcmIterations = iters
            }
